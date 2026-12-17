import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFileSync } from 'node:fs';
import { calculatedPurchaseReference, measuredPurchaseReference, hasPurchaseCostPrecision, roundPurchaseFactor, purchaseReferenceSource, referenceCostForUnit } from '../src/lib/warehouse-purchases/model.ts';
const kg = {id:'kg', dimensionId:'peso',dimensionCode:'peso',factorToBase:1};
const arroba = {...kg,id:'arroba',factorToBase:11.25};
const libra = {...kg,id:'libra',factorToBase:0.453592};
const units=[kg,arroba,libra];
const box={id:'box',productId:'p',baseUnitId:'kg',conversionFactorToBase:22.5};
const sack={...box,id:'sack',conversionFactorToBase:50};
for (const [name,price,source,target,expected] of [
 ['KG → ARROBA',12.4,kg,arroba,139.5], ['ARROBA → KG',225,arroba,kg,20],
 ['KG → LIBRA',12.4,kg,libra,5.6245408],
 ['ARROBA → configured CUARTILLA',225,arroba,{...kg,factorToBase:2.7},54],
 ['zero cost',0,kg,arroba,0], ['decimal rounding',1.000000005,kg,kg,1.00000001],
]) test(name,()=>assert.equal(referenceCostForUnit(price,source,target),expected));
for (const [presentation,price,target,expected] of [[box,270,kg,12],[box,270,arroba,135],[sack,600,kg,12]]) {
 test(`${presentation.id} → ${target.id}`,()=>assert.equal(calculatedPurchaseReference(String(price),purchaseReferenceSource('p',{unitId:null,presentationId:presentation.id},units,[box,sack]),target),expected));
}
test('commercial/variable presentation without measurement has no equivalence',()=>assert.equal(purchaseReferenceSource('p',undefined,units,[box]),null));
test('presentation from another product is rejected',()=>assert.equal(purchaseReferenceSource('other',{unitId:null,presentationId:'box'},units,[box]),null));
test('legacy dimension cannot manufacture a physical conversion',()=>assert.equal(purchaseReferenceSource('p',{unitId:'kg',presentationId:null},[{...kg,dimensionCode:'legacy_dump'}],[]),null));
test('missing cost and incompatible dimensions return null',()=>{assert.equal(calculatedPurchaseReference('',kg,arroba),null);assert.equal(referenceCostForUnit(12,kg,{...arroba,dimensionId:'unidad'}),null)});
test('changing source, reference and cost recalculates',()=>{assert.equal(calculatedPurchaseReference('12.4',kg,arroba),139.5);assert.equal(calculatedPurchaseReference('20',kg,arroba),225);assert.equal(calculatedPurchaseReference('20',arroba,kg),1.77777778)});

test('variable package uses this purchase measurement, not a universal package factor',()=>{
 assert.equal(measuredPurchaseReference('270','1','22.5',kg,arroba),135);
 assert.equal(measuredPurchaseReference('270','1','',kg,arroba),null);
 assert.equal(measuredPurchaseReference('270','1','0',kg,arroba),null);
});

test("purchase cost precision matches numeric(18,4) persistence",()=>{assert.equal(hasPurchaseCostPrecision(12.1234),true);assert.equal(hasPurchaseCostPrecision(12.12345),false)});

test('export retains stored history and separates the informative reference',()=>{
 const route=readFileSync(new URL('../src/app/api/ingresos/compras-almacen.xlsx/route.ts',import.meta.url),'utf8');
 assert.match(route,/row.referencePrice,/);
 assert.match(route,/row.referencePriceOrigin/);
 assert.match(route,/informative/);
 assert.match(route,/calculatedPurchaseReference/);
 assert.match(route,/measuredPurchaseReference/);
 assert.match(route,/auth.user.role !== "administrador"/);
});

test('disabled mappings and presentations are not safe automatic sources',()=>{
 assert.equal(purchaseReferenceSource('p',{unitId:'kg',presentationId:null,isActive:false},units,[box]),null);
 assert.equal(purchaseReferenceSource('p',{unitId:null,presentationId:'box'},units,[{...box,isActive:false}]),null);
});
test('inactive reference units do not calculate',()=>assert.equal(calculatedPurchaseReference('12.4',kg,{...arroba,isActive:false}),null));

test('physical snapshot ratio matches RPC precision without redefining the commercial unit',()=>{
 assert.equal(roundPurchaseFactor(1/11.25),0.088888889);
 assert.equal(calculatedPurchaseReference('12.4',kg,arroba),139.5);
});
test('new migration replaces only one reference denominator in each reviewed RPC',()=>{
 const migration=readFileSync(new URL('../supabase/migrations/20261215120000_qb_purchase_reference_commercial_equivalence.sql',import.meta.url),'utf8');
 for (const file of ['20261022090000_qb_warehouse_purchase_draft_edit.sql','20261129110000_qb_audited_warehouse_purchase_rectification.sql']) {
  const source=readFileSync(new URL('../supabase/migrations/'+file,import.meta.url),'utf8');
  const functions=source.split(/create or replace function public\./).slice(1);
  for (const fn of functions.filter(fn=>/^(create_qb_warehouse_purchase_draft|update_qb_warehouse_purchase_draft|rectify_qb_confirmed_warehouse_purchase)\(/.test(fn))) {
   assert.equal(fn.split('(v_factor * v_base_unit.conversion_factor_to_base)').length-1,1);
  }
 }
 assert.match(migration,/v_count = 1/);
 assert.match(migration,/v_count = 0/);
 assert.match(migration,/manual review required/);
 assert.doesNotMatch(migration,/update public\.|insert into public\.|delete from public\./i);
});
test('fixed presentation estimate remains available without applying a measurement',()=>{
 assert.equal(calculatedPurchaseReference('270',purchaseReferenceSource('p',{unitId:null,presentationId:'box'},units,[box]),arroba),135);
 const physicalInventoryCost=270/20;
 assert.equal(physicalInventoryCost,13.5);
 assert.notEqual(physicalInventoryCost*11.25,135);
});


test('measured fixed presentation wins and rounds to the persisted physical precision',()=>{
 assert.equal(measuredPurchaseReference('270','2','44.6',kg,arroba,kg),136.21076233);
 assert.equal(measuredPurchaseReference('10','1','0.123456789',kg,kg,kg),80.9998623);
 assert.equal(measuredPurchaseReference('10','1','2',libra,arroba,{...kg,dimensionId:'unidad'}),null);
});
