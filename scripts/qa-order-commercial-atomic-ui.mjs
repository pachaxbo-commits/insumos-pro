import {writeFileSync,mkdirSync,existsSync} from 'node:fs';
import {spawnSync,spawn} from 'node:child_process';
import {join} from 'node:path';
import {randomUUID,randomBytes} from 'node:crypto';
import {createClient} from '@supabase/supabase-js';
import {chromium,expect} from '@playwright/test';
import assert from 'node:assert/strict';
import ExcelJS from 'exceljs';
const container='supabase_db_qb-pr33-qa-147',output='docs/qa-pr35-atomic-20261216';mkdirSync(output,{recursive:true});
function sql(input){const r=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-At'],{input,encoding:'utf8'});if(r.status)throw Error(r.stderr);return r.stdout.trim();}
const status=spawnSync(process.execPath,['node_modules/supabase/dist/supabase.js','status','--workdir',join(process.env.TEMP,'qb-pr33-qa-147'),'--output','json'],{encoding:'utf8'});assert.equal(status.status,0);
const local=JSON.parse(status.stdout);assert.equal(local.API_URL,'http://127.0.0.1:56321');
const client=createClient(local.API_URL,local.ANON_KEY,{auth:{persistSession:false}});
const email=`measured-${randomUUID()}@qa.invalid`,password=randomBytes(24).toString('base64url')+'!aA1';
const qaAdmin=createClient(local.API_URL,local.SERVICE_ROLE_KEY,{auth:{persistSession:false}});
const {data,error}=await qaAdmin.auth.admin.createUser({email,password,email_confirm:true});if(error)throw Error('Cannot create synthetic QA user: '+error.message);
const signedIn=await client.auth.signInWithPassword({email,password});if(signedIn.error)throw Error('Cannot authenticate synthetic QA user: '+signedIn.error.message);
sql(`insert into profiles(id,full_name,role,is_active) values('${data.user.id}','Admin QA medición','administrador',true); notify pgrst,'reload schema';`);
const kg=sql("select id from qb_units where code='kg';");
function memorySnapshot(){return sql(`select jsonb_build_object('product',(select to_jsonb(p) from products p where id='${product}'),'allowed',(select jsonb_agg(to_jsonb(a) order by id) from qb_product_allowed_units a where product_id='${product}'),'audit',(select jsonb_agg(to_jsonb(a) order by id) from audit_logs a where entity_id='${product}'));`);}


const product=randomUUID(),name='QA SIMPLE SACO '+product.slice(0,6),customer=randomUUID(),location=randomUUID();
sql(`insert into auth.users(id,email) values('${customer}','qa-simple-${customer}@qa.invalid');insert into customer_accounts(id,email,full_name,business_name,responsible_name,phone) values('${customer}','qa-simple-${customer}@qa.invalid','Mica simple','Mica simple','QA','70000000');insert into qb_customer_locations(id,customer_account_id,address) values('${location}','${customer}','Dirección sintética QA');insert into products(id,name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable,controls_actual_weight) values('${product}','${name}',0,0,0,999,true,true,false);insert into qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,base_sale_price,is_qb_active,is_visible_in_qb_catalog) values('${product}','${kg}','${kg}','${kg}','${kg}',20,true,true);`);
const tomato=randomUUID(),tomatoName='QA CAJA SIN PESAR '+tomato.slice(0,6);
sql(`insert into products(id,name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable) values('${tomato}','${tomatoName}',0,0,0,999,true,true);insert into qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,base_sale_price,is_qb_active,is_visible_in_qb_catalog) values('${tomato}','${kg}','${kg}','${kg}','${kg}',20,true,true);`);
const fixed=await client.rpc('save_qb_product_presentation',{p_product_id:tomato,p_id:null,p_expected_updated_at:null,p_name:'CAJA',p_symbol:'CAJA',p_quantity:22.5,p_purchase:true,p_order:true,p_sale:false,p_active:true});if(fixed.error)throw Error(fixed.error.message);
if(existsSync('.env')||existsSync('.env.local'))throw Error('QA worktree must not contain env files');
const server=spawn(process.execPath,['node_modules/next/dist/bin/next','dev','--port','3448'],{env:{...process.env,NEXT_PUBLIC_SUPABASE_URL:local.API_URL,NEXT_PUBLIC_SUPABASE_ANON_KEY:local.ANON_KEY,SUPABASE_SERVICE_ROLE_KEY:'',NEXT_PUBLIC_SITE_URL:'http://localhost:3448'},stdio:'ignore',windowsHide:true});
let browser;
try {
 for(let i=0;i<120;i++){try{if((await fetch('http://localhost:3448/login')).ok)break;}catch{}await new Promise(r=>setTimeout(r,500));}
 browser=await chromium.launch({headless:true,channel:'chrome'});const page=await browser.newPage({viewport:{width:1600,height:1000}});const errors=[];page.on('pageerror',e=>errors.push(e.message));
 await page.goto('http://localhost:3448/login');await page.locator('[name=email]').fill(email);await page.locator('[name=password]').fill(password);await page.getByRole('button',{name:/Ingresar|Iniciar/i}).click();await page.waitForURL(url=>!url.pathname.includes('/login'));
 await page.goto('http://localhost:3448/ingresos/compras-almacen?date=2026-12-19');
 await page.getByRole('button',{name:'+ Agregar fila',exact:true}).click();await page.getByRole('button',{name:'Seleccionar producto…',exact:true}).click();await page.getByRole('dialog').getByRole('textbox').fill(name);await page.getByRole('option',{name,exact:true}).click();
 await page.getByLabel('Unidad de compra fila 1',{exact:true}).selectOption('commercial:SACO');assert.equal(await page.getByLabel('Nombre de presentación comercial fila 1',{exact:true}).count(),0);
 await page.getByLabel('Cantidad fila 1',{exact:true}).fill('2');await page.getByLabel('Precio unitario fila 1',{exact:true}).fill('225');await page.getByLabel('Cantidad física fila 1',{exact:true}).fill('45');await page.getByLabel('Unidad física fila 1',{exact:true}).selectOption(kg);
 await page.evaluate(()=>window.scrollTo(0,0));await page.screenshot({path:`${output}/compra-saco-sin-configurar.png`,fullPage:true});
 await page.getByRole('button',{name:'Guardar borrador',exact:true}).click();await expect(page.getByLabel('Cantidad efectiva para '+name,{exact:true})).toHaveValue('45',{timeout:30000});
 const purchaseRow=page.getByRole('row').filter({hasText:name});await purchaseRow.getByRole('button',{name:'Confirmar ingreso',exact:true}).click();await page.getByRole('dialog',{name:'Confirmar ingreso a stock'}).getByRole('button',{name:'Confirmar ingreso',exact:true}).click();
 await expect(purchaseRow.getByText('Confirmado · protegido',{exact:true})).toBeVisible();assert.equal(Number(sql(`select stock_current from products where id='${product}'`)),45);
 await page.getByRole('button',{name:'+ Agregar fila',exact:true}).click();await page.getByRole('button',{name:'Seleccionar producto…',exact:true}).click();await page.getByRole('dialog').getByRole('textbox').fill(tomatoName);await page.getByRole('option',{name:tomatoName,exact:true}).click();
 await page.getByLabel('Unidad de compra fila 1',{exact:true}).selectOption('presentation:'+fixed.data);await page.getByLabel('Cantidad fila 1',{exact:true}).fill('2');await page.getByLabel('Precio unitario fila 1',{exact:true}).fill('270');await expect(page.getByLabel('Cantidad física fila 1',{exact:true})).toHaveValue('');
 await page.getByRole('button',{name:'Guardar borrador',exact:true}).click();const fixedRow=page.getByRole('row').filter({hasText:tomatoName});await fixedRow.getByRole('button',{name:'Confirmar ingreso',exact:true}).click();await page.getByRole('dialog',{name:'Confirmar ingreso a stock'}).getByRole('button',{name:'Confirmar ingreso',exact:true}).click();await expect(fixedRow.getByText('Confirmado · protegido',{exact:true})).toBeVisible();
 assert.equal(Number(sql(`select stock_current from products where id='${tomato}'`)),45);assert.equal(sql(`select actual_base_quantity_recorded from qb_merchandise_receipt_lines where product_id='${tomato}'`),'f');await expect(fixedRow.getByText('Calculado por equivalencia; sin pesaje real.',{exact:true})).toBeVisible();await fixedRow.screenshot({path:`${output}/caja-calculada-sin-pesaje.png`});
 await page.goto('http://localhost:3448/pedidos');await page.locator('#internal-customer').selectOption(customer);await page.locator('#internal-location').selectOption(location);await page.getByRole('button',{name:'Continuar a productos →',exact:true}).click();
 await page.getByLabel('Buscar en todos los productos',{exact:true}).fill(name);await page.getByRole('checkbox',{name:'Seleccionar '+name,exact:true}).check();
 const beforeSelection=memorySnapshot();
 await page.getByLabel('Unidad de '+name,{exact:true}).selectOption('commercial:SACO');
 await expect(page.getByLabel('Unidad de '+name,{exact:true})).not.toHaveValue('',{timeout:30000});
 // Cancelling after selection must leave the whole product, mappings and audit untouched.
 await page.getByRole('button',{name:'Cerrar',exact:true}).click();
 assert.equal(memorySnapshot(),beforeSelection);
 await page.reload();await page.locator('#internal-customer').selectOption(customer);await page.locator('#internal-location').selectOption(location);await page.getByRole('button',{name:'Continuar a productos →',exact:true}).click();
 await page.getByLabel('Buscar en todos los productos',{exact:true}).fill(name);await page.getByRole('checkbox',{name:'Seleccionar '+name,exact:true}).check();
 await page.getByLabel('Unidad de '+name,{exact:true}).selectOption('commercial:SACO');
 await page.getByLabel('Cantidad de '+name,{exact:true}).fill('1');
 assert.equal(memorySnapshot(),beforeSelection);
 // Block the save request before it reaches the server; retain draft and retry unchanged.
 await page.route('**/pedidos',route=>route.request().method()==='POST'?route.abort('failed'):route.continue());
 await page.getByRole('button',{name:'Crear pedido · 1 producto',exact:true}).click();
 await expect(page.getByText(/Conservamos tus datos para que puedas intentarlo nuevamente/)).toBeVisible();
 assert.equal(memorySnapshot(),beforeSelection);await expect(page.getByLabel('Cantidad de '+name,{exact:true})).toHaveValue('1');
 await page.unroute('**/pedidos');await page.evaluate(()=>window.scrollTo(0,0));await page.screenshot({path:`${output}/pedido-saco-sin-configurar.png`,fullPage:true});await page.getByRole('button',{name:'Crear pedido · 1 producto',exact:true}).click();
 await expect.poll(()=>Number(sql(`select count(*) from qb_order_items where product_id='${product}'`))).toBe(1);
 const item=sql(`select id from qb_order_items where product_id='${product}'`),order=sql(`select order_id from qb_order_items where id='${item}'`);
 const operationalDate=sql(`select operational_date from qb_orders where id='${order}'`);
 await page.goto('http://localhost:3448/matriz-operativa?date='+operationalDate);await expect(page.getByRole('row').filter({hasText:name}).getByText(/Medición de compra del/)).toBeVisible();
 await page.evaluate(()=>window.scrollTo(0,0));await page.screenshot({path:`${output}/orientacion-no-medicion.png`,fullPage:true});
 assert.equal(sql(`select physical_measurement_required from qb_order_items where id='${item}'`),'t');assert.equal(sql(`select coalesce(base_quantity::text,'NULL') from qb_order_items where id='${item}'`),'NULL');
 const prep=await client.rpc('save_qb_matrix_preparation_with_check_reset',{p_order_item_id:item,p_expected_version:0,p_prepared_quantity:1,p_preparation_check:true,p_actual_weight_value:21,p_actual_weight_unit_id:kg,p_actual_weight_factor_to_kg:1,p_clear_actual_weight:false,p_display_unit_id:'original',p_note:'QA medido una vez',p_pending_base_quantity:0,p_external_base_quantity:0,p_review_base_quantity:0,p_origin_plan_confirmed:true,p_auto_fill_quantity:false,p_reset_auto_fill_quantity:false,p_idempotency_key:randomUUID()});if(prep.error)throw Error(prep.error.message);
 const fin=await client.rpc('finalize_qb_matrix_preparation',{p_order_id:order,p_expected_updated_at:sql(`select updated_at from qb_orders where id='${order}'`),p_idempotency_key:randomUUID()});if(fin.error)throw Error(fin.error.message);
 await page.reload();await page.screenshot({path:`${output}/preparacion-peso-conservado.png`,fullPage:true});
 for(const width of [390,768,1024,1280,1600]) {await page.setViewportSize({width,height:1000});for(const [label,path] of [['compras','/ingresos/compras-almacen?date=2026-12-19'],['pedidos','/pedidos'],['matriz','/matriz-operativa?date='+operationalDate]]) {const navigation=await page.goto('http://localhost:3448'+path);assert.equal(navigation.status(),200);await expect(page.getByRole('heading',{name:label==='compras'?'Hoja de Compras para Almacén':label==='pedidos'?'Crear pedidos':'Preparación y entregas',exact:true})).toBeVisible();await page.evaluate(()=>window.scrollTo(0,0));assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));await page.screenshot({path:`${output}/${label}-${width}.png`,fullPage:true});}}
 const response=await page.request.get('http://localhost:3448/api/ingresos/compras-almacen.xlsx?date=2026-12-19');assert.equal(response.status(),200);const book=new ExcelJS.Workbook();const buffer=await response.body();await book.xlsx.load(buffer);writeFileSync(`${output}/compras.xlsx`,buffer);
 assert.deepEqual(errors,[]);writeFileSync(`${output}/ui.json`,JSON.stringify({selectionCancellationUnchanged:true,networkFailureUnchanged:true,successfulSaveCommitsMemory:true,authenticated:true,fixedPurchaseWithoutReweighing:true,fixedPurchaseNotMarkedMeasured:true,purchaseUnitWithoutConfiguration:true,unitRemembered:true,orderSackWithoutProductVisit:true,estimateNotStoredAsMeasured:true,pendingPhysicalOrderBase:null,physicalStock:45,preparationWeight:21,excelHTTP:200,viewports:[390,768,1024,1280,1600],runtimeErrors:errors},null,2));console.log('PASS authenticated simplified purchase/order, remembered label, estimate-only hint, saved preparation measurement, responsive and Excel');
} finally{await browser?.close();if(process.platform==='win32' && server.exitCode===null)spawnSync('taskkill',['/PID',String(server.pid),'/T','/F'],{stdio:'ignore',windowsHide:true});else server.kill();}
