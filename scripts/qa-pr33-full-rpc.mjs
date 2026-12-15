import assert from 'node:assert/strict';
import { randomBytes, randomUUID } from 'node:crypto';
import { spawnSync, spawn } from 'node:child_process';
import { readFileSync, writeFileSync, existsSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { createClient } from '@supabase/supabase-js';
import { chromium, expect } from '@playwright/test';
import ExcelJS from 'exceljs';

const container='supabase_db_qb-pr33-qa-147';
const output='docs/qa/purchase-reference-prices/final-qa';
mkdirSync(output,{recursive:true});
const date='2026-12-15';
const targetNames=['create_qb_warehouse_purchase_draft','update_qb_warehouse_purchase_draft','rectify_qb_confirmed_warehouse_purchase'];
function sql(query){
  const r=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-At'],{input:query,encoding:'utf8'});
  if(r.status)throw new Error(r.stderr.slice(-3000));
  return r.stdout.trim();
}
const json=query=>JSON.parse(sql(query));
const uiOnly=process.argv.includes('--ui-only');
const evidence=uiOnly?JSON.parse(readFileSync(`${output}/rpc-evidence.json`,'utf8')):{environment:{container,api:'http://127.0.0.1:56321',app:'http://localhost:3443',baseMigrations:Number(sql('select count(*) from supabase_migrations.schema_migrations;'))}};
assert.equal(Number(sql('select count(*) from supabase_migrations.schema_migrations;')),uiOnly?148:147,'Require the isolated QA migration baseline');
const result=spawnSync(process.execPath,['node_modules/supabase/dist/supabase.js','status','--workdir',join(process.env.TEMP,'qb-pr33-qa-147'),'--output','json'],{encoding:'utf8'});
assert.equal(result.status,0,'Local QA status unavailable');
const local=JSON.parse(result.stdout);
assert.equal(local.API_URL,'http://127.0.0.1:56321','Refuse any remote Supabase URL');
const client=createClient(local.API_URL,local.ANON_KEY,{auth:{persistSession:false,autoRefreshToken:false}});
const password=randomBytes(24).toString('base64url')+'!aA1';
const email=`pr33-${randomUUID()}@qa.invalid`;
const {data:created,error:createError}=await client.auth.signUp({email,password});
if(createError)throw new Error(createError.message);
const userId=created.user.id;
sql(`insert into public.profiles(id,full_name,role,is_active) values ('${userId}','Admin PR33 QA','administrador',true);`);
async function rpc(name,args){const r=await client.rpc(name,args);if(r.error)throw new Error(name+': '+r.error.message);return r.data;}
if(!uiOnly){
const ids=json(`with dimension as (
 insert into public.qb_unit_dimensions(code,name,base_unit_code) values ('peso','Peso QA','kg') returning id
), units as (
 insert into public.qb_units(dimension_id,code,name,symbol,conversion_factor_to_base,is_base)
 select dimension.id,v.code,v.name,v.symbol,v.factor,v.is_base from dimension cross join
 (values ('kg','Kilogramo','KG',1::numeric,true),('arroba','Arroba','ARROBA',11.25,false),('libra','Libra','LIBRA',0.453592,false),('cuartilla','Cuartilla','CUARTILLA',2.7,false)) v(code,name,symbol,factor,is_base) returning *
) select jsonb_object_agg(code,id) from units;`);
const products={};
for(const label of ['HISTORICO','KG','MANUAL','CAJA','VARIABLE','RECTIFICACION','BASE ARROBA']){
 const base=label==='BASE ARROBA'?ids.arroba:ids.kg;
 const id=sql(`insert into public.products(name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable) values ('QA PR33 ${label}',0,0,0,999,true,true) returning id;`).split('\n')[0];
 sql(`insert into public.qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,base_sale_price,is_qb_active) values ('${id}','${base}','${base}','${base}','${ids.arroba}',777,true);`);
 const mapping=sql(`insert into public.qb_product_allowed_units(product_id,usage_context,unit_id,is_active) values ('${id}','recepcion','${ids.kg}',true) returning id;`).split('\n')[0];
 products[label]={id,base,mapping};
}
sql("notify pgrst,'reload schema';");
await new Promise(resolve=>setTimeout(resolve,1000));
const box=await rpc('save_qb_product_presentation',{p_product_id:products.CAJA.id,p_id:null,p_expected_updated_at:null,p_name:'CAJA FIJA QA 22,5 KG',p_symbol:'CAJA',p_quantity:22.5,p_purchase:true,p_order:false,p_sale:false,p_active:true});
const boxMapping=sql(`select id from public.qb_product_allowed_units where product_id='${products.CAJA.id}' and presentation_id='${box}' and usage_context='recepcion';`);
async function line(receipt){const r=await client.from('qb_merchandise_receipt_lines').select('*').eq('receipt_id',receipt).single();if(r.error)throw new Error(r.error.message);return r.data;}
async function create(label,{cost=12.4,quantity=2,reference=139.5,origin='calculated',kind='universal_unit',note=label}={}){
 const p=products[label],commercial=kind==='commercial_unmeasured',presentation=kind==='product_presentation';
 const factor=commercial?0:presentation?22.5:Number((p.base===ids.arroba?1/11.25:1).toFixed(9));
 const receipt=await rpc('create_qb_warehouse_purchase_draft',{
  p_receipt_date:date,p_product_id:p.id,p_allowed_unit_id:commercial?null:presentation?boxMapping:p.mapping,
  p_source_kind:kind,p_source_unit_id:commercial||presentation?null:ids.kg,p_product_presentation_id:presentation?box:null,
  p_source_label:commercial?'SACO VARIABLE QA':presentation?'CAJA':'KG',p_source_quantity:quantity,
  p_base_unit_id:p.base,p_base_unit_symbol:p.base===ids.arroba?'ARROBA':'KG',p_base_quantity:Number((quantity*factor).toFixed(6)),
  p_conversion_factor:factor,p_unit_cost:cost,p_total_cost:Number((cost*quantity).toFixed(4)),
  p_reference_unit_id:reference===null?null:ids.arroba,p_reference_price:reference,p_reference_price_origin:reference===null?null:origin,
  p_notes:`QA PR33 ${note}`,p_dimension_code:'peso',p_snapshot:{fixture:'PR33 integration',source_kind:kind}});
 return line(receipt);
}
async function update(row,patch={}){
 const args={p_line_id:row.id,p_expected_updated_at:row.updated_at,p_source_quantity:Number(row.source_quantity),p_unit_cost:Number(row.unit_cost),
  p_allowed_unit_id:row.allowed_unit_id,p_commercial_label:row.source_kind==='commercial_unmeasured'?row.source_label:null,
  p_reference_unit_id:row.reference_unit_id,p_reference_price:row.reference_price,p_reference_price_origin:row.reference_price_origin,p_notes:row.notes,
  p_effective_quantity:row.actual_base_quantity_recorded?Number(row.base_quantity):null,p_effective_unit_id:row.actual_base_quantity_recorded?row.base_unit_id:null,...patch};
 await rpc('update_qb_warehouse_purchase_draft',args);return line(row.receipt_id);
}
async function confirm(row){await rpc('confirm_qb_warehouse_purchase_draft',{p_receipt_id:row.receipt_id});return line(row.receipt_id);}
let historical=await create('HISTORICO',{reference:150,origin:'manual'});
historical=await update(historical,{p_effective_quantity:2,p_effective_unit_id:ids.kg});
historical=await confirm(historical);
const otherFunctions=()=>json(`select coalesce(jsonb_object_agg(p.oid::text,md5(pg_get_functiondef(p.oid))),'{}') from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','private','auth') and p.prokind='f' and p.proname not in (${targetNames.map(n=>`'${n}'`).join(',')});`);
const contracts=()=>json(`select jsonb_agg(jsonb_build_object('name',p.proname,'signature',pg_get_function_identity_arguments(p.oid),'result',pg_get_function_result(p.oid),'owner',pg_get_userbyid(p.proowner),'acl',p.proacl::text,'securityDefiner',p.prosecdef,'config',p.proconfig,'body',p.prosrc) order by p.proname) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname in (${targetNames.map(n=>`'${n}'`).join(',')});`);
const tableDigests=()=>json(`select jsonb_build_object('purchases',(select md5(coalesce(jsonb_agg(to_jsonb(t) order by id)::text,'')) from public.qb_merchandise_receipt_lines t),'movements',(select md5(coalesce(jsonb_agg(to_jsonb(t) order by id)::text,'')) from public.inventory_movements t),'lots',(select md5(coalesce(jsonb_agg(to_jsonb(t) order by id)::text,'')) from public.inventory_lots t),'receipts',(select md5(coalesce(jsonb_agg(to_jsonb(t) order by id)::text,'')) from public.qb_receipts t),'receipt_lines',(select md5(coalesce(jsonb_agg(to_jsonb(t) order by id)::text,'')) from public.qb_receipt_lines t));`);
const before=contracts(),otherBefore=otherFunctions(),dataBefore=tableDigests();
const migration=readFileSync('supabase/migrations/20261215120000_qb_purchase_reference_commercial_equivalence.sql','utf8');
sql(migration);
const after=contracts();
assert.equal(before.length,3);assert.equal(after.length,3);
for(let i=0;i<3;i++){
 const kind=before[i].name==='create_qb_warehouse_purchase_draft'?'v_kind':'v_source_kind';
 const {body:oldBody,...oldContract}=before[i],{body:newBody,...newContract}=after[i];
 assert.deepEqual(newContract,oldContract);
 const old='(v_factor * v_base_unit.conversion_factor_to_base)';
 assert.equal(oldBody.split(old).length-1,1);
 assert.equal(newBody,oldBody.replace(old,`(v_source_unit.conversion_factor_to_base * (case when ${kind} = 'product_presentation' then v_presentation.conversion_factor_to_base else 1 end))`));
}
assert.deepEqual(otherFunctions(),otherBefore);assert.deepEqual(tableDigests(),dataBefore);
sql(migration);assert.deepEqual(contracts(),after);assert.deepEqual(tableDigests(),dataBefore);
evidence.migration={completeRPCs:after.map(contract=>Object.fromEntries(Object.entries(contract).filter(([key])=>key!=='body'))),allOtherFunctionsUnchanged:Object.keys(otherBefore).length,dataDigestsPreserved:dataBefore,idempotence:true};
sql("insert into supabase_migrations.schema_migrations(version,name) values ('20261215120000','qb_purchase_reference_commercial_equivalence'); notify pgrst,'reload schema';");
let kg=await create('KG');assert.equal(Number(kg.reference_price),139.5);
kg=await update(kg,{p_unit_cost:20,p_reference_price:225,p_reference_price_origin:'calculated'});assert.equal(Number(kg.reference_price),225);
let manual=await create('MANUAL',{reference:148,origin:'manual'});manual=await update(manual,{p_unit_cost:20});assert.equal(Number(manual.reference_price),148);assert.equal(manual.reference_price_origin,'manual');
let fixed=await create('CAJA',{quantity:1,cost:270,reference:135,kind:'product_presentation'});fixed=await update(fixed,{p_effective_quantity:20,p_effective_unit_id:ids.kg});assert.equal(Number(fixed.reference_price),135);assert.equal(Number(fixed.base_quantity),20);
fixed=await confirm(fixed);
const fixedLot=json(`select row_to_json(lot) from public.inventory_lots lot join public.qb_merchandise_receipt_movements m on m.id=lot.source_receipt_movement_id where m.line_id='${fixed.id}';`);assert.equal(Number(fixedLot.unit_cost),13.5);assert.equal(Number(fixedLot.initial_quantity),20);
let variable=await create('VARIABLE',{cost:270,quantity:1,reference:null,kind:'commercial_unmeasured',note:'VARIABLE SIN PESO'});assert.equal(variable.reference_price,null);assert.equal(Number(variable.base_quantity),0);
const withoutWeight=await line(variable.receipt_id);
variable=await update(variable,{p_effective_quantity:22.5,p_effective_unit_id:ids.kg,p_reference_unit_id:ids.arroba,p_reference_price:135,p_reference_price_origin:'calculated',p_notes:'QA PR33 VARIABLE MEDIDA'});assert.equal(Number(variable.reference_price),135);
const variableMissing=await create('VARIABLE',{cost:270,quantity:1,reference:null,kind:'commercial_unmeasured',note:'VARIABLE SIN PESO PERSISTIDA'});
const baseArroba=await create('BASE ARROBA');assert.equal(Number(baseArroba.reference_price),139.5);
let rectified=await create('RECTIFICACION');rectified=await update(rectified,{p_effective_quantity:2,p_effective_unit_id:ids.kg});rectified=await confirm(rectified);
const oldMovement=json(`select row_to_json(m) from public.inventory_movements m join public.qb_merchandise_receipt_movements r on r.inventory_movement_id=m.id where r.line_id='${rectified.id}';`);
const oldLot=json(`select row_to_json(l) from public.inventory_lots l join public.qb_merchandise_receipt_movements r on r.id=l.source_receipt_movement_id where r.line_id='${rectified.id}';`);
const rectificationArgs={p_line_id:rectified.id,p_expected_updated_at:rectified.updated_at,p_product_id:rectified.product_id,p_source_quantity:2,p_unit_cost:20,p_allowed_unit_id:rectified.allowed_unit_id,p_commercial_label:null,p_reference_unit_id:ids.arroba,p_reference_price:225,p_reference_price_origin:'calculated',p_notes:'QA PR33 RECTIFICADA',p_effective_quantity:2,p_effective_unit_id:ids.kg,p_reason:'QA PR33 correccion auditada del costo de compra',p_idempotency_key:randomUUID()};
const event=await rpc('rectify_qb_confirmed_warehouse_purchase',rectificationArgs);
const replay=await rpc('rectify_qb_confirmed_warehouse_purchase',rectificationArgs);
assert.equal(replay.replayed,true);assert.deepEqual({...replay,replayed:false},event);
rectified=await line(rectified.receipt_id);assert.equal(Number(rectified.reference_price),225);
assert.deepEqual(json(`select row_to_json(m) from public.inventory_movements m where id='${oldMovement.id}';`),oldMovement);
const audit=json(`select row_to_json(a) from public.qb_warehouse_purchase_rectifications a where line_id='${rectified.id}';`);
assert.equal(Number(audit.previous_snapshot.unit_cost),12.4);assert.equal(Number(audit.corrected_snapshot.unit_cost),20);
assert.equal(Number(audit.previous_snapshot.reference_price),139.5);assert.equal(Number(audit.corrected_snapshot.reference_price),225);
await confirm(fixed);assert.equal(Number(sql(`select count(*) from public.inventory_lots l join public.qb_merchandise_receipt_movements m on m.id=l.source_receipt_movement_id where m.receipt_id='${fixed.receipt_id}';`)),1);
const anonymous=createClient(local.API_URL,local.ANON_KEY,{auth:{persistSession:false}});
const noAuth=await anonymous.rpc('update_qb_warehouse_purchase_draft',{p_line_id:kg.id,p_expected_updated_at:kg.updated_at,p_source_quantity:2,p_unit_cost:20,p_allowed_unit_id:kg.allowed_unit_id,p_commercial_label:null,p_reference_unit_id:ids.arroba,p_reference_price:225,p_reference_price_origin:'calculated',p_notes:'denied',p_effective_quantity:null,p_effective_unit_id:null});assert.ok(noAuth.error);
const historicalAfter=await line(historical.receipt_id);assert.equal(Number(historicalAfter.reference_price),150);assert.equal(historicalAfter.reference_price_origin,'manual');
assert.equal(Number(sql(`select sale_price from public.products where id='${products.CAJA.id}';`)),999);
evidence.persistence={kg:await line(kg.receipt_id),manual:await line(manual.receipt_id),fixed:await line(fixed.receipt_id),variableWithoutMeasurement:withoutWeight,variableMeasured:await line(variable.receipt_id),variableMissing:await line(variableMissing.receipt_id),baseArroba:await line(baseArroba.receipt_id),historical:historicalAfter,rectified,rectification:event,oldMovementPreserved:true,oldLotId:oldLot.id,fixedFifoCost:Number(fixedLot.unit_cost),anonymousDenied:true};
console.log('PASS: complete RPCs, JWT/RLS, persistence, manual/fixed/variable references, FIFO, rectification, contracts and idempotence');
writeFileSync(`${output}/rpc-evidence.json`,JSON.stringify(evidence,null,2));
}

if(existsSync('.env')||existsSync('.env.local'))throw new Error('QA runner requires a worktree without .env files');
const server=spawn(process.execPath,['node_modules/next/dist/bin/next','dev','--port','3443'],{env:{...process.env,NEXT_PUBLIC_SUPABASE_URL:local.API_URL,NEXT_PUBLIC_SUPABASE_ANON_KEY:local.ANON_KEY,SUPABASE_SERVICE_ROLE_KEY:'',NEXT_PUBLIC_SITE_URL:'http://localhost:3443'},stdio:'ignore',windowsHide:true});
let browser;
try{
 for(let attempt=0;attempt<120;attempt++){try{if((await fetch('http://localhost:3443/login')).ok)break;}catch{}await new Promise(r=>setTimeout(r,500));}
 browser=await chromium.launch({headless:true,channel:'chrome'});const page=await browser.newPage({viewport:{width:1800,height:1100}});
 await page.goto('http://localhost:3443/login');await page.locator('[name=email]').fill(email);await page.locator('[name=password]').fill(password);await page.getByRole('button',{name:/Ingresar|Iniciar/i}).click();await page.waitForURL(url=>!url.pathname.includes('/login'));
 await page.goto(`http://localhost:3443/ingresos/compras-almacen?date=${date}`);
 await expect(page.getByRole('heading',{name:'Hoja de Compras para Almacén',exact:true})).toBeVisible();
 await page.reload();
 await expect(page.getByLabel('Precio referencial de QA PR33 KG',{exact:true})).toHaveValue('225');
 await expect(page.getByLabel('Precio referencial de QA PR33 MANUAL',{exact:true})).toHaveValue('148');
 await expect(page.getByText(/Histórico guardado: Bs 150,00/)).toBeVisible();
 await expect(page.getByText(/Referencia informativa actual: Bs 139,50/)).toBeVisible();
 await page.screenshot({path:`${output}/authenticated-reload.png`,fullPage:true});
 const response=await page.request.get(`http://localhost:3443/api/ingresos/compras-almacen.xlsx?date=${date}`);assert.equal(response.status(),200);
 const buffer=await response.body();writeFileSync(`${output}/authenticated-purchases.xlsx`,buffer);
 const book=new ExcelJS.Workbook();await book.xlsx.load(buffer);const sheet=book.getWorksheet('Compras almacén');
 const exported=[];sheet.eachRow(row=>{if(String(row.getCell(2).value).startsWith('QA PR33'))exported.push({product:row.getCell(2).value,stored:row.getCell(8).value,origin:row.getCell(11).value,informative:row.getCell(12).value});});
 assert.equal(exported.find(row=>row.product==='QA PR33 HISTORICO').stored,150);assert.equal(exported.find(row=>row.product==='QA PR33 HISTORICO').informative,139.5);
 assert.equal(exported.find(row=>row.product==='QA PR33 MANUAL').stored,148);assert.equal(exported.find(row=>row.product==='QA PR33 MANUAL').origin,'manual');
 assert.equal(exported.find(row=>row.product==='QA PR33 KG').stored,225);
 assert.equal(exported.find(row=>row.product==='QA PR33 CAJA').stored,135);assert.equal(exported.find(row=>row.product==='QA PR33 CAJA').informative,135);
 evidence.ui={authenticated:true,reloadVerified:true,exportHTTP:response.status(),exported};writeFileSync(`${output}/rpc-evidence.json`,JSON.stringify(evidence,null,2));
 console.log('PASS: authenticated QA reload and real XLSX endpoint preserving historical/manual/informative references');
}finally{await browser?.close();server.kill();}
