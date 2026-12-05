import {beforeAll, expect, it} from 'vitest';
import {readFileSync} from 'node:fs';
import {Register, initSync} from '../src/wasm/asset_register.js';
import {equipmentCsv,equipmentRow} from '../src/report.js';

beforeAll(() => initSync({module: readFileSync(new URL('../src/wasm/asset_register_bg.wasm', import.meta.url))}));

it('rejects invalid changes without modifying the live equipment record', () => {
  const register = new Register('[]');
  const at = '2026-11-01T12:00:00.000Z';
  const fields = {name:'Meter', serial:'M-1', location:'Shelf', condition:'Good', note:''};
  const apply = (id, action, data) => register.apply(id, action, JSON.stringify(data), at);
  try {
    apply('meter', 'register', fields);
    const saved = register.snapshot();
    expect(() => apply('duplicate', 'register', {...fields, serial:'m-1'})).toThrow();
    expect(() => apply('meter', 'assign', {...fields, person:'Holder', due:'2025-02-29'})).toThrow();
    expect(() => apply('meter', 'return', fields)).toThrow();
    expect(register.snapshot()).toBe(saved);
    apply('meter','edit',{...fields,location:'Lab'});
    expect(JSON.parse(register.snapshot())[0]).toMatchObject({location:'Lab',history:JSON.parse(saved)[0].history});
  } finally {
    register.free();
  }
});


it('reports the same due date against each loan’s site calendar', () => {
  const instant = new Date('2026-10-31T23:00:00.000Z');
  const asset = (name,zone) => {
    const site = {id:name,name,zone};
    return {name,serial:'fixture',location:'Shelf',history:[
      {kind:'register',site}, {kind:'assign',site,due:'2026-10-31',person:'Holder'},
    ]};
  };
  const tokyo = equipmentRow(asset('Tokyo','Asia/Tokyo'),instant);
  const west = equipmentRow(asset('West','America/Los_Angeles'),instant);
  expect(tokyo).toMatchObject({today:'2026-11-01',late:true});
  expect(west).toMatchObject({today:'2026-10-31',late:false});
  expect(equipmentCsv([tokyo])).toContain('Asia/Tokyo,2026-11-01,Assigned,Holder,2026-10-31,Yes');
  expect(equipmentCsv([tokyo])).not.toContain('West');
});

it('keeps the loss owner visible through a handoff and closes the case against a separate replacement', () => {
  const register = new Register('[]');
  const at = '2026-11-01T12:00:00.000Z';
  const fields = {location:'Desk',condition:'Good',note:''};
  const apply = (id,action,data) => register.apply(id,action,JSON.stringify({...fields,...data}),at);
  const row = () => equipmentRow(JSON.parse(register.snapshot())[0],new Date(at));
  try {
    apply('radio','register',{name:'Radio',serial:'R-1'});
    apply('spare','register',{name:'Spare radio',serial:'R-2'});
    apply('key','register',{name:'Key',serial:'K-1'});
    apply('radio','assign',{person:'Outgoing borrower',note:'Issued at shift start'});
    apply('radio','loss',{followUp:'Outgoing custodian',condition:'Fair',note:'Missing at relief'});
    expect(row()).toMatchObject({state:'Lost',condition:'Fair',holder:'',lastHolder:'Outgoing borrower',
      followUp:'Outgoing custodian'});
    expect(() => apply('radio','follow-up',{followUp:'Incoming custodian',note:'Shift changed'})).toThrow();
    apply('radio','follow-up',{followUp:'Incoming custodian',condition:'Fair',note:'Shift changed'});
    expect(equipmentCsv([row()])).toContain('Fair,Outgoing borrower,Incoming custodian');
    expect(() => apply('radio','replace',{condition:'Fair',replacementId:'radio',note:'Source is missing'})).toThrow();
    apply('radio','replace',{condition:'Fair',replacementId:'spare',note:'Issued spare'});
    expect(row()).toMatchObject({state:'Replaced',condition:'Fair',followUp:'',replacementId:'spare'});
    apply('key','loss',{followUp:'Incoming custodian',note:'Key missing'});
    expect(() => apply('key','replace',{replacementId:'spare',note:'Spare is already in use'})).toThrow();
    apply('key','recover',{condition:'Damaged',note:'Recovered at the gate'});
    const copy=new Register(register.snapshot());
    try { expect(copy.snapshot()).toBe(register.snapshot()); } finally { copy.free(); }
  } finally {
    register.free();
  }
});
