import assert from 'node:assert/strict';
import {test} from 'node:test';
import {previousPurchaseEstimate,commercialLabelKey} from '../src/lib/units/commercial-memory.ts';
const row={productId:'p',label:'SACO',commercialQuantity:2,physicalQuantity:45,physicalUnitId:'kg',observedAt:'2026-12-16T12:00:00Z'};
test('last measurement is an informational estimate, scoped to product, label and physical unit',()=>{
 const rows=[row];const before=structuredClone(rows);
 assert.deepEqual(previousPurchaseEstimate(rows,'p',' saco ',1,'kg'),{quantity:22.5,date:'2026-12-16'});
 assert.equal(previousPurchaseEstimate(rows,'other','SACO',1,'kg'),null);
 assert.equal(previousPurchaseEstimate(rows,'p','CAJA',1,'kg'),null);
 assert.equal(previousPurchaseEstimate(rows,'p','SACO',1,'unidad'),null);
 assert.deepEqual(rows,before);
});
test('a later sack has its own observation, never an averaged or definitive factor',()=>{
 const latest={...row,commercialQuantity:1,physicalQuantity:20};
 assert.equal(previousPurchaseEstimate([latest,row],'p','SACO',1,'kg').quantity,20);
 assert.equal(previousPurchaseEstimate([{...row,physicalQuantity:null}],'p','SACO',1,'kg'),null);
 assert.equal(previousPurchaseEstimate([{...row,commercialQuantity:0}],'p','SACO',1,'kg'),null);
 assert.equal(commercialLabelKey('  saco  grande '),'SACO GRANDE');
});
