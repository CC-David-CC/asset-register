import {beforeAll, expect, it} from 'vitest';
import {readFileSync} from 'node:fs';
import {Register, initSync} from '../src/wasm/asset_register.js';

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
