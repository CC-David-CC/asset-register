import './register.css';
import initialize, {Register} from './wasm/asset_register.js';
import wasmUrl from './wasm/asset_register_bg.wasm?url';
import {encodeBytes,decodeBytes} from './attachments.js';
import { equipmentCsv, equipmentRow, eventDate, lastOperationalEvent, siteOf, statusOf, timeZone } from './report.js';
const conditions = ['Good', 'Fair', 'Damaged'];

const runtime = initialize({module_or_path: wasmUrl});

function node(tag,text,attrs={}) {
  const element=document.createElement(tag);
  if(text!==null) element.textContent=text;
  for(const [key,value] of Object.entries(attrs)) element.setAttribute(key,value);
  return element;
}
function button(text,action,primary=false){
  const control=node('button',text,{type:'button',class:primary?'primary':''});
  control.onclick=action;return control;
}
function field(label,name,value='',options=null,type='text'){
  const row=node('label',label);
  const control=node(options?'select':'input',null,{name});
  if(options) for(const opt of options) {
    const option=typeof opt==='string'?{label:opt,value:opt}:opt;
    control.append(node('option',option.label,{value:option.value}));
  }
  else control.type=type;
  control.value=value;row.append(control);return row;
}
const labels = { register:'Registered', assign:'Assigned', return:'Returned', repair:'Sent for repair',
  repaired:'Repair completed', retire:'Retired', loss:'Reported lost', recover:'Recovered', transfer:'Transferred',
  'follow-up':'Follow-up reassigned', replace:'Replaced' };
const eventActions = {
  register: ['Register equipment', 'Register'],
  edit: ['Edit equipment', 'Apply changes'],
  assign: ['Assign equipment', 'Assign'],
  return: ['Record return', 'Confirm return'],
  repair: ['Send for repair', 'Start repair'],
  repaired: ['Record completed repair', 'Complete repair'],
  retire: ['Retire equipment', 'Confirm retirement'],
  loss: ['Report loss', 'Confirm loss'],
  'follow-up':['Assign follow-up', 'Save follow-up'],
  recover: ['Record recovery', 'Confirm recovery'],
  replace: ['Record replacement', 'Confirm replacement'],
  transfer: ['Transfer equipment', 'Confirm transfer'],
};
const availableActions = {
  Available:['assign','repair','retire','loss'], Assigned:['return','loss'],
  'In repair':['repaired','retire','loss'], Lost:['follow-up','recover','replace'], Retired:[], Replaced:[],
};
const pageSize = 50;

function siteDirectory(sites, assets) {
  if (!Array.isArray(sites) || sites.length > 200) throw Error('Invalid Asset Register sites.');
  const byId = new Map();
  const names = new Set();
  for (const site of sites) {
    const name = typeof site?.name === 'string' ? site.name.trim() : '';
    if (!name || name !== site.name || [...name].length > 100 || names.has(name.toLowerCase()) ||
        typeof site.id !== 'string' || !/^[a-z0-9-]{1,64}$/i.test(site.id) || byId.has(site.id) || !timeZone(site.zone)) {
      throw Error('Invalid Asset Register sites.');
    }
    byId.set(site.id,site);
    names.add(name.toLowerCase());
  }
  for (const asset of assets) for (const event of asset.history) {
    for (const ref of [event.site,event.from_site]) {
      if (!ref) continue;
      const known = byId.get(ref.id);
      if (!known || known.name !== ref.name || known.zone !== ref.zone) throw Error('Invalid equipment site reference.');
    }
  }
  return byId;
}

function download(csv) {
  const url=URL.createObjectURL(new Blob([csv],{type:'text/csv;charset=utf-8'}));
  const anchor=node('a',null,{href:url,download:'asset-register-report.csv'});
  document.body.append(anchor);anchor.click();anchor.remove();
  setTimeout(()=>URL.revokeObjectURL(url),1000);
}

window.mountJsonProject({app:'asset-register',version:1,async prepare(doc,session){
  await runtime;
  const register = new Register(JSON.stringify(doc ? doc.assets : []));
  let assets = JSON.parse(register.snapshot());
  let sites = doc?.sites === undefined ? [] : doc.sites;
  let bySite;
  try { bySite=siteDirectory(sites,assets); }
  catch(error) { register.free();throw error; }
  function apply(id, kind, fields) {
    register.apply(id, kind, JSON.stringify(fields), new Date().toISOString());
    assets = JSON.parse(register.snapshot());
  }
  let selected=assets[0]?.id,changed,pending=false,uploading=false,active=false;
  let statusFilter='All equipment',siteFilter='',search='',page=0;
  const find=()=>assets.find(asset=>asset.id===selected);
  function render(){
    const root=document.querySelector('#app'),item=find();
    const now=new Date();
    const header=node('header',null),brand=node('div',null,{class:'brand'});
    brand.append(node('img',null,{src:'./asset-register.png',alt:''}),node('h1','Asset Register'));
    header.append(brand,node('span',session.displayName));
    const layout=node('div',null,{class:'layout'}),list=node('aside',null),detail=node('section',null);
    const choose=id=>{if(pending && !confirm('Discard the unfinished form?'))return;pending=false;selected=id;render();};
    const status=field('Availability','status-filter',statusFilter,['All equipment','Available','Assigned','Overdue','Unavailable','In repair','Lost','Retired','Replaced']);
    const site=field('Site','site-filter',siteFilter,[{label:'All sites',value:''},{label:'No site',value:'@none'},
      ...sites.map(entry=>({label:entry.name,value:entry.id}))]);
    const query=field('Search equipment','equipment-search',search,null,'search');
    const items=node('div',null,{class:'equipment-list'});
    const total=node('p',null,{role:'status'});
    const report=node('p',null,{class:'availability-totals'});
    let current=[];
    const exportButton=button('Export CSV',()=>{drawEquipment();download(equipmentCsv(current));});
    const prev=button('Previous',()=>{page--;drawEquipment();});
    const next=button('Next',()=>{page++;drawEquipment();});
    status.querySelector('select').onchange=(event)=>{statusFilter=event.target.value;page=0;drawEquipment();};
    site.querySelector('select').onchange=(event)=>{siteFilter=event.target.value;page=0;drawEquipment();};
    query.querySelector('input').oninput=(event)=>{search=event.target.value;page=0;drawEquipment();};
    const controls=node('div',null,{class:'actions'});
    controls.append(button('Register equipment',()=>form('register'),true),button('Add site',addSite));
    const paging=node('div',null,{class:'actions'});
    paging.append(prev,next);
    list.append(node('h2','Equipment'),controls,query,site,status,total,report,exportButton,items,paging);
    function drawEquipment() {
      const reportTime=new Date();
      const rows=assets.map(asset=>equipmentRow(asset,reportTime));
      const term=search.trim().toLowerCase();
      current=rows.filter(row=>{
        if(siteFilter && (row.site?.id || '@none')!==siteFilter) return false;
        if(term && ![row.asset.name,row.asset.serial,row.asset.location,row.site?.name,row.holder,row.lastHolder,row.followUp]
          .some(value=>value?.toLowerCase().includes(term))) return false;
        if(statusFilter==='All equipment') return true;
        if(statusFilter==='Overdue') return row.late;
        if(statusFilter==='Unavailable') return row.state!=='Available';
        return statusFilter===row.state;
      });
      const count=current.length;
      page=Math.max(0,Math.min(page,Math.ceil(count/pageSize)-1));
      const start=page*pageSize;
      const end=Math.min(start+pageSize,count);
      total.textContent=`${count} of ${assets.length} equipment records${count>pageSize?` · showing ${start+1}–${end}`:''}`;
      const late=current.filter(row=>row.late).length;
      const available=current.filter(row=>row.state==='Available').length;
      report.textContent=`${available} available · ${count-available} unavailable · ${late} overdue`;
      exportButton.disabled=!count;
      prev.disabled=page===0;
      next.disabled=end>=count;
      items.replaceChildren();
      for(const row of current.slice(start,end)){
        const asset=row.asset;
        const entry=button(asset.name,()=>choose(asset.id));
        entry.className='asset';entry.setAttribute('aria-current',String(asset.id===selected));
        entry.append(node('small',[asset.serial,row.site?.name,asset.location,row.late?'Overdue':row.state,
          row.condition,row.holder || (row.followUp && 'Follow-up: '+row.followUp)].filter(Boolean).join(' · ')));
        items.append(entry);
      }
    }
    drawEquipment();
    if(!item) detail.append(node('h2','No equipment registered'));
    else {
      const row=equipmentRow(item,now),state=row.state;
      detail.append(node('h2',item.name),node('p',[item.serial,row.site?.name,item.location].filter(Boolean).join(' · ')),
        node('strong',state==='Assigned'?'Assigned to '+row.holder:state),
        node('p',`${state==='Lost' || state==='Replaced'?'Last known condition':'Condition'}: ${row.condition}`));
      if(state==='Lost'){
        if(row.lastHolder) detail.append(node('p','Last holder: '+row.lastHolder));
        detail.append(node('p',row.followUp?'Follow-up assigned to '+row.followUp:'Follow-up needs an assignee.'));
      }
      if(row.replacementId){
        const replacement=assets.find(asset=>asset.id===row.replacementId);
        detail.append(button('Open replacement '+replacement.name,()=>choose(replacement.id)));
      }
      if(row.due) detail.append(node('p',`${row.late?'Overdue · ':''}Due ${row.due} · ${row.zone}`,row.late?{class:'overdue'}:{}));
      const actions=node('div',null,{class:'actions'});
      for (const [index, action] of availableActions[state].entries()) actions.append(button(eventActions[action][0],()=>form(action),index===0));
      if(state==='Available' && sites.some(site=>site.id!==row.site?.id)) actions.append(button(eventActions.transfer[0],()=>form('transfer')));
      actions.append(button('Edit equipment',()=>form('edit')));
      detail.append(actions,node('h3','History'));
      const history=node('ol',null);
      for(const event of item.history.toReversed()){
        const line=node('li',null);
        line.append(node('b',labels[event.kind]+(event.person?' · '+event.person:'')),
          node('small',eventDate(event)+' · '+event.condition+(event.due?' · Due '+event.due:'')));
        if(event.kind==='transfer') line.append(node('p',`${event.from_site?.name || 'No site'} → ${event.site.name}${event.location?' · '+event.location:''}`));
        else if(event.site) line.append(node('p',event.site.name));
        if(event.followUp) line.append(node('p','Follow-up assigned to '+event.followUp));
        if(event.replacementId){
          const replacement=assets.find(asset=>asset.id===event.replacementId);
          line.append(node('p',`Replacement: ${replacement.name}${replacement.serial?' · '+replacement.serial:''}`));
        }
        if(event.note)line.append(node('p',event.note));history.append(line);
      }
      detail.append(history,node('h3','Attachments'));
      const upload=node('input',null,{type:'file','aria-label':'Attach document'});
      upload.onchange=async()=>{
        const f=upload.files[0];if(!f)return;
        uploading=true;
        try {
          const data=encodeBytes(new Uint8Array(await f.arrayBuffer()));
          if(!active)return;
          apply(item.id, 'attach', {id:crypto.randomUUID(),name:f.name,type:f.type,size:f.size,data});
          changed();render();
        }finally{uploading=false;}
      };
      detail.append(upload);
      for(const f of item.attachments){
        detail.append(button(f.name,()=>{
          const blob=new Blob([decodeBytes(f.data)],{type:'application/octet-stream'});
          const url=URL.createObjectURL(blob);node('a',null,{href:url,download:f.name}).click();setTimeout(()=>URL.revokeObjectURL(url),1000);
        }));
      }
    }
    layout.append(list,detail);root.replaceChildren(header,layout);
  }
  function form(kind){
    const item=find(),edit=kind==='edit',metadata=edit||kind==='register';
    if(pending && !confirm('Discard the unfinished form?'))return;
    pending=false;
    const panel=document.querySelector('#app section');
    const box=node('form',null);
    panel.replaceChildren(node('h2',eventActions[kind][0]),box);
    if(metadata)box.append(field('Equipment name','name',edit?item.name:''),field('Serial number','serial',edit?item.serial:''),field('Location','location',edit?item.location:''));
    if(kind==='register' || kind==='transfer'){
      const choices=sites.filter(entry=>kind==='register'||entry.id!==siteOf(item)?.id)
        .map(entry=>({label:`${entry.name} · ${entry.zone}`,value:entry.id}));
      if(choices.length)box.append(field(kind==='transfer'?'Destination site':'Site','site-id','',[
        {label:kind==='transfer'?'Choose a site':'No site',value:''},...choices,
      ]));
    }
    if(kind==='transfer')box.append(field('Destination location detail','location'));
    if(kind==='assign')box.append(field('Assign to','person'),field('Return due','due','',null,'date'));
    if(kind==='loss' || kind==='follow-up'){
      const row=equipmentRow(item,new Date());
      const assignee=field('Assign follow-up to','followUp',row.holder || row.followUp);
      const input=assignee.querySelector('input');
      input.required=true;input.maxLength=120;
      box.append(assignee);
    }
    if(kind==='replace'){
      const used=new Set(assets.map(asset=>lastOperationalEvent(asset).replacementId).filter(Boolean));
      const choices=assets.filter(asset=>asset.id!==item.id && statusOf(asset)==='Available' && !used.has(asset.id))
        .map(asset=>({label:[asset.name,asset.serial].filter(Boolean).join(' · '),value:asset.id}));
      box.append(field('Replacement equipment','replacementId','',[{label:'Choose available equipment',value:''},...choices]));
      if(!choices.length) box.append(node('p','Register an available replacement in this register first.'));
    }
    const reasonRequired = ['repair','repaired','retire','loss','follow-up','recover','replace','transfer'].includes(kind);
    const keepCondition = kind==='follow-up' || kind==='replace';
    if(!edit){
      if(!keepCondition) box.append(field('Condition','condition',item?.history.at(-1)?.condition??'Good',conditions));
      box.append(field(reasonRequired?'Reason':'Note','note'));
    }
    const error=node('p','',{role:'alert'}),actions=node('div',null,{class:'actions'});
    const save=node('button',eventActions[kind][1],{type:'submit',class:'primary'});
    actions.append(save,button('Cancel',()=>{pending=false;render();}));box.append(error,actions);
    box.oninput=()=>{if(!pending)changed();pending=true;};
    box.onsubmit=e=>{
      e.preventDefault();
      const values=Object.fromEntries(new FormData(box));
      if(keepCondition) values.condition=lastOperationalEvent(item).condition;
      try {
        const id = kind === 'register' ? crypto.randomUUID() : item.id;
        if(values['site-id']) values.site=bySite.get(values['site-id']);
        apply(id, kind, values);
        selected = id;
        pending=false;changed();render();
      }catch(err){error.textContent=err.message ?? String(err);}
    };
    box.querySelector('input,select').focus();
  }
  function addSite(){
    if(pending && !confirm('Discard the unfinished form?'))return;
    pending=false;
    const panel=document.querySelector('#app section'), box=node('form',null);
    panel.replaceChildren(node('h2','Add site'),box);
    const error=node('p','',{role:'alert'});
    const name=field('Site name','site-name');
    const zone=field('IANA time zone','site-zone');
    name.querySelector('input').maxLength=100;
    zone.querySelector('input').maxLength=80;
    zone.querySelector('input').placeholder='Asia/Tokyo';
    const actions=node('div',null,{class:'actions'});
    actions.append(node('button','Save site',{type:'submit',class:'primary'}),button('Cancel',()=>{pending=false;render();}));
    box.append(name,zone,node('small','The time zone sets the calendar day for overdue dates at this site.'),error,actions);
    box.oninput=()=>{if(!pending)changed();pending=true;};
    box.onsubmit=event=>{
      event.preventDefault();
      const name=nameValue(box,'site-name').trim(), zone=timeZone(nameValue(box,'site-zone'));
      if(!name || !zone){error.textContent='Enter a name and a valid IANA time zone.';return;}
      const next=[...sites,{id:crypto.randomUUID(),name,zone}];
      try { bySite=siteDirectory(next,assets); }
      catch {error.textContent='Choose a unique site name. A register can hold up to 200 sites.';return;}
      sites=next;pending=false;changed();render();
    };
    box.querySelector('input').focus();
  }
  const nameValue=(form,name)=>new FormData(form).get(name);
  return {
    activate(dirty){changed=dirty;active=true;render();},
    dispose(){active=false;register.free();},
    snapshot(){
      if(pending || uploading)throw Error('Finish the open form or attachment before saving the register.');
      return {assets,sites};
    },
  };
}});
