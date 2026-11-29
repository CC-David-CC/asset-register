import {describe,it,expect} from 'vitest';
import {equipment,transition,readRegister} from '../src/register.js';

const fields={name:'Fixture meter',serial:'M-1',location:'Test room'};
const create=()=>({...equipment(fields,null,[]),history:transition([],'register')});

describe('equipment lifecycle',()=>{
  it('records registration, checkout and the returning holder in order',()=>{
    const item=create();
    const assigned=transition(item.history,'assign',{person:'Fixture holder',due:'2026-12-07'});
    const returned=transition(assigned,'return',{condition:'Fair',note:'Case marked'});
    expect(returned.map(r=>r.kind)).toEqual(['register','assign','return']);
    expect(returned.at(-1)).toMatchObject({person:'Fixture holder',condition:'Fair'});
    expect(readRegister({assets:[{...item,history:returned}]})).toHaveLength(1);
    expect(item.history).toHaveLength(1);
  });
  it('rejects double assignments, unassigned returns and impossible dates',()=>{
    const item=create();
    expect(()=>transition(item.history,'return')).toThrow();
    expect(()=>transition(item.history,'assign',{person:'Name',due:'2026-02-31'})).toThrow();
    const assigned=transition(item.history,'assign',{person:'Holder'});
    expect(()=>transition(assigned,'assign',{person:'Other'})).toThrow();
  });
  it('preserves history and attachments when metadata is edited and refuses duplicate serials',()=>{
    const item=create();const edit=equipment({...fields,name:'Updated'},item,[item]);
    expect(edit.history).toEqual(item.history);expect(edit.attachments).toEqual(item.attachments);
    expect(()=>equipment({...fields,serial:'m-1'},null,[item])).toThrow(/serial/);
  });
  it('rejects malformed records, forged returns and damaged attachment bytes before opening',()=>{
    const item=create();
    for(const bad of [null,{...item,id:''},{...item,history:[{kind:'return'}]},
      {...item,attachments:[{id:'f',name:'doc',type:'text/plain',size:2,data:'YQ=='}]}]){
      expect(()=>readRegister({assets:[bad]})).toThrow(/Invalid/);
    }
    expect(()=>readRegister({assets:[item,item]})).toThrow(/Invalid/);
  });
  it('loads embedded data and allows empty registers',()=>{
    const item=create();item.attachments=[{id:'f',name:'doc',type:'text/plain',size:1,data:'YQ=='}];
    expect(readRegister(JSON.parse(JSON.stringify({assets:[item]})))).toEqual([item]);
    expect(readRegister({assets:[]})).toEqual([]);
  });
});
