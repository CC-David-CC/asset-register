import './register.css';
import {equipment,transition,conditions,readRegister,encodeBytes,decodeBytes} from './register.js';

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
  if(options) for(const opt of options) control.append(node('option',opt,{value:opt}));
  else control.type=type;
  control.value=value;row.append(control);return row;
}
const date=new Intl.DateTimeFormat(undefined,{dateStyle:'medium',timeStyle:'short'});
const labels={register:'Registered',assign:'Assigned',return:'Returned'};

window.mountJsonProject({app:'asset-register',version:1,async prepare(doc,session){
  const assets=doc?readRegister(doc):[];
  let selected=assets[0]?.id,changed,pending=false,uploading=false,active=false;
  const find=()=>assets.find(asset=>asset.id===selected);
  function render(){
    const root=document.querySelector('#app'),item=find();
    const header=node('header',null),brand=node('div',null,{class:'brand'});
    brand.append(node('img',null,{src:'./asset-register.png',alt:''}),node('h1','Asset Register'));
    header.append(brand,node('span',session.displayName));
    const layout=node('div',null,{class:'layout'}),list=node('aside',null),detail=node('section',null);
    const choose=id=>{if(pending && !confirm('Discard the unfinished form?'))return;pending=false;selected=id;render();};
    list.append(node('h2','Equipment'),button('Register equipment',()=>form('register'),true));
    for(const asset of assets){
      const entry=button(asset.name,()=>choose(asset.id));entry.className='asset';entry.setAttribute('aria-current',String(asset.id===selected));
      entry.append(node('small',asset.serial||asset.location||'Equipment'));list.append(entry);
    }
    if(!item) detail.append(node('h2','No equipment registered'));
    else {
      const last=item.history.at(-1),assigned=last.kind==='assign';
      detail.append(node('h2',item.name),node('p',[item.serial,item.location].filter(Boolean).join(' · ')),node('strong',assigned?'Assigned to '+last.person:'Available'));
      const actions=node('div',null,{class:'actions'});
      actions.append(button(assigned?'Record return':'Assign equipment',()=>form(assigned?'return':'assign'),true),button('Edit equipment',()=>form('edit')));
      detail.append(actions,node('h3','History'));
      const history=node('ol',null);
      for(const event of item.history.toReversed()){
        const line=node('li',null);
        line.append(node('b',labels[event.kind]+(event.person?' · '+event.person:'')),
          node('small',date.format(new Date(event.at))+' · '+event.condition+(event.due?' · Due '+event.due:'')));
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
          item.attachments.push({id:crypto.randomUUID(),name:f.name,type:f.type,size:f.size,data});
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
    panel.replaceChildren(node('h2',({edit:'Edit equipment',register:'Register equipment',assign:'Assign equipment',return:'Record return'})[kind]),box);
    if(metadata)box.append(field('Equipment name','name',edit?item.name:''),field('Serial number','serial',edit?item.serial:''),field('Location','location',edit?item.location:''));
    if(kind==='assign')box.append(field('Assign to','person'),field('Return due','due','',null,'date'));
    if(!edit)box.append(field('Condition','condition',item?.history.at(-1)?.condition??'Good',conditions),field('Note','note'));
    const error=node('p','',{role:'alert'}),actions=node('div',null,{class:'actions'});
    const save=node('button',({register:'Register',edit:'Apply changes',assign:'Assign',return:'Confirm return'})[kind],{type:'submit',class:'primary'});
    actions.append(save,button('Cancel',()=>{pending=false;render();}));box.append(error,actions);
    box.oninput=()=>{if(!pending)changed();pending=true;};
    box.onsubmit=e=>{
      e.preventDefault();
      const values=Object.fromEntries(new FormData(box));
      try {
        if(metadata){
          const updated=equipment(values,edit?item:null,assets);
          if(edit)assets[assets.indexOf(item)]=updated;
          else {updated.history=transition([],kind,values);assets.push(updated);}
          selected=updated.id;
        }else item.history=transition(item.history,kind,values);
        pending=false;changed();render();
      }catch(err){error.textContent=err.message;}
    };
    box.querySelector('input,select').focus();
  }
  return {
    activate(dirty){changed=dirty;active=true;render();},
    dispose(){active=false;},
    snapshot(){
      if(pending || uploading)throw Error('Finish the open form or attachment before saving the register.');
      return {assets};
    },
  };
}});
