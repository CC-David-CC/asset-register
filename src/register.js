const nonempty = v => typeof v === 'string' && v.trim().length > 0;
const conditions = ['Good','Fair','Damaged'];
export {conditions};

export function encodeBytes(bytes) {
  let binary='';
  for(let offset=0;offset<bytes.length;offset+=8192) binary+=String.fromCharCode(...bytes.subarray(offset,offset+8192));
  return btoa(binary);
}
export function decodeBytes(encoded) {
  const bytes=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));
  if(encodeBytes(bytes)!==encoded) throw Error('Invalid attachment encoding.');
  return bytes;
}

function required(value,label){
  if(!nonempty(value)) throw Error('Enter '+label+'.');
  return value.trim();
}

export function equipment(fields, existing, list) {
  const name=required(fields.name,'an equipment name');
  const serial=fields.serial.trim();
  if(serial && list.some(item=>item.id!==existing?.id && item.serial.toLowerCase()===serial.toLowerCase())) {
    throw Error('That serial number is already registered.');
  }
  return {...(existing ?? {id:crypto.randomUUID(),history:[],attachments:[]}),name,serial,location:fields.location.trim()};
}

function eventAfter(prior,kind,{person='',condition='Good',note='',due=''},at) {
  if(kind==='register' ? !!prior : kind==='assign' ? !prior || prior.kind==='assign' : kind==='return' ? prior?.kind!=='assign' : true) {
    throw Error('This action is unavailable in the current equipment state.');
  }
  if(!conditions.includes(condition)) throw Error('Choose an equipment condition.');
  if(due && (!/^\d{4}-\d\d-\d\d$/.test(due) || !Number.isFinite(Date.parse(due)) || new Date(due).toISOString().slice(0,10)!==due)) {
    throw Error('Enter a valid return date.');
  }
  return {kind,at,person:kind==='assign'?required(person,'the holder’s name'):kind==='return'?prior.person:'',
    due:kind==='assign'?due:'',condition,note:note.trim()};
}

export function transition(history,kind,fields={},at=new Date().toISOString()) {
  return [...history,eventAfter(history.at(-1),kind,fields,at)];
}

export function readRegister(data) {
  const invalid=()=>{throw Error('Invalid Asset Register project.');};
  if(!Array.isArray(data?.assets)) invalid();
  const ids=new Set(),serials=new Set();
  for(const a of data.assets) {
    if(!nonempty(a?.id) || ids.has(a.id) || !nonempty(a.name) || typeof a.location!=='string' || typeof a.serial!=='string' ||
       !Array.isArray(a.history) || !a.history.length || !Array.isArray(a.attachments)) invalid();
    ids.add(a.id);
    const serial=a.serial.trim().toLowerCase();
    if(serial && serials.has(serial)) invalid();
    serials.add(serial);
    let prior;
    for(const event of a.history){
      if(!event || !nonempty(event.at) || !Number.isFinite(Date.parse(event.at)) ||
         !['person','condition','note','due'].every(k=>typeof event[k]==='string')) invalid();
      try {
        const next=eventAfter(prior,event.kind,event,event.at);
        if(next.person!==event.person || next.due!==event.due) invalid();
        prior=next;
      } catch {invalid();}
    }
    const fileIds=new Set();
    for(const f of a.attachments) {
      if(!nonempty(f?.id) || fileIds.has(f.id) || !nonempty(f.name) || typeof f.type!=='string' ||
         !Number.isSafeInteger(f.size) || f.size<0 || typeof f.data!=='string') invalid();
      try {if(decodeBytes(f.data).length!==f.size) invalid();}
      catch {invalid();}
      fileIds.add(f.id);
    }
  }
  return data.assets;
}
