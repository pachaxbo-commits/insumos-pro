import {readFileSync,writeFileSync,mkdirSync,existsSync} from 'node:fs';
import {spawnSync,spawn} from 'node:child_process';
import {join} from 'node:path';
import {randomUUID,randomBytes} from 'node:crypto';
import {createClient} from '@supabase/supabase-js';
import {chromium,expect} from '@playwright/test';
import ExcelJS from 'exceljs';
import assert from 'node:assert/strict';
const container='supabase_db_qb-pr33-qa-147',output='docs/qa-correcciones-20261217';mkdirSync(output,{recursive:true});
function sql(input){const r=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-At'],{input,encoding:'utf8'});if(r.status)throw Error(r.stderr);return r.stdout.trim();}
const status=spawnSync(process.execPath,['node_modules/supabase/dist/supabase.js','status','--workdir',join(process.env.TEMP,'qb-pr33-qa-147'),'--output','json'],{encoding:'utf8'});assert.equal(status.status,0);
const local=JSON.parse(status.stdout);assert.equal(local.API_URL,'http://127.0.0.1:56321');
const admin=createClient(local.API_URL,local.SERVICE_ROLE_KEY,{auth:{persistSession:false}});
const email=`correcciones-${randomUUID()}@qa.invalid`,password=randomBytes(24).toString('base64url')+'!aA1';
const {data,error}=await admin.auth.admin.createUser({email,password,email_confirm:true});if(error)throw Error(error.message);
sql(`insert into profiles(id,full_name,role,is_active) values('${data.user.id}','Admin QA correcciones','administrador',true); notify pgrst,'reload schema';`);
// Preserve the complete real RPC path, keeping this fixture only in the isolated local DB.
sql(readFileSync('supabase/tests/qb_provision_commercial_qa_fixture.sql','utf8'));
const provisionDate=sql("select max(operational_date) from qb_orders");
sql(readFileSync('supabase/tests/qb_physical_inventory_basis_rollback.sql','utf8').replace(/rollback;\s*$/i,'commit;'));
const product=randomUUID(),name='QA PIMENTÓN CARGAR KG '+product.slice(0,6);
const kg=sql("select id from qb_units where code='kg'"),unit=sql("select id from qb_units where code='unidad'");
sql(`insert into products(id,name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable) values('${product}','${name}',5,0,0,100,true,true);insert into qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,is_qb_active) values('${product}','${unit}','${unit}','${unit}',true);`);
if(existsSync('.env')||existsSync('.env.local'))throw Error('QA must not load an env file');
const server=spawn(process.execPath,['node_modules/next/dist/bin/next','dev','--webpack','--port','3448'],{env:{...process.env,NEXT_PUBLIC_SUPABASE_URL:local.API_URL,NEXT_PUBLIC_SUPABASE_ANON_KEY:local.ANON_KEY,SUPABASE_SERVICE_ROLE_KEY:'',NEXT_PUBLIC_SITE_URL:'http://localhost:3448'},stdio:'ignore',windowsHide:true});
let browser;const evidence={runtimeErrors:[],views:[]};
try{
 for(let i=0;i<120;i++){try{if((await fetch('http://localhost:3448/login')).ok)break;}catch{}await new Promise(r=>setTimeout(r,500));}
 browser=await chromium.launch({headless:true,channel:'chrome'});const page=await browser.newPage({viewport:{width:1600,height:1000}});page.on('pageerror',e=>evidence.runtimeErrors.push(e.message));
 await page.goto('http://localhost:3448/login');await page.locator('[name=email]').fill(email);await page.locator('[name=password]').fill(password);await page.getByRole('button',{name:/Ingresar|Iniciar/i}).click();await page.waitForURL(u=>!u.pathname.includes('/login'));
 await page.goto('http://localhost:3448/ingresos/compras-almacen?date=2026-12-17');
 await page.getByRole('button',{name:'+ Agregar fila',exact:true}).click();await page.getByRole('button',{name:'Seleccionar producto…',exact:true}).click();await page.getByRole('dialog').getByRole('textbox').fill(name);await page.getByRole('option',{name,exact:true}).click();
 await page.getByLabel('Unidad de compra fila 1',{exact:true}).selectOption('commercial:SACO');
 await page.getByLabel('Cantidad fila 1',{exact:true}).fill('2');await page.getByLabel('Precio unitario fila 1',{exact:true}).fill('225');await page.getByLabel('Unidad física fila 1',{exact:true}).selectOption(kg);await page.getByLabel('Cantidad física fila 1',{exact:true}).fill('45');
 await page.screenshot({path:`${output}/pimenton-saco-kg-nuevo.png`,fullPage:true});
 await page.getByRole('button',{name:'Guardar borrador',exact:true}).click();await expect(page.getByLabel('Cantidad efectiva para '+name,{exact:true})).toHaveValue('45',{timeout:45000});
 await page.reload();await expect(page.getByLabel('Cantidad efectiva para '+name,{exact:true})).toHaveValue('45');
 const stored=JSON.parse(sql(`select row_to_json(t) from(select source_quantity,source_label,base_quantity,base_unit_symbol,physical_inventory_unit_id from qb_merchandise_receipt_lines where product_id='${product}')t`));assert.equal(stored.base_unit_symbol,'KG');assert.equal(Number(stored.base_quantity),45);evidence.purchase=stored;
 await page.screenshot({path:`${output}/pimenton-borrador-recargado.png`,fullPage:true});
 for(const width of [390,768,1024,1600]){await page.setViewportSize({width,height:1000});for(const [view,path] of [['provision',`/matriz-operativa/mercado?date=${provisionDate}`],['stock','/stock'],['recibos','/recibos?section=borradores']]){await page.goto('http://localhost:3448'+path);await expect(page.locator('main').first()).toBeVisible();if(view==='provision'){await expect(page.getByText('Pedido comercial',{exact:true})).toHaveCount(0);assert.equal(await page.locator('table:visible').count(),1);
 const table=page.locator('table:visible');assert.equal(await table.locator('tbody tr').count(),5);
 for(const [name,unit,total] of [['NARANJA','UNIDAD','15'],['PAPA HOLANDESA MEDIANA','ARROBA','2'],['PIMENTÓN ROJO','UNIDAD','7'],['TOMATE','KG','5'],['TOMATE','CAJA','2']]){
 const row=table.locator('tbody tr').filter({has:page.getByRole('cell',{name,exact:true})}).filter({has:page.getByRole('cell',{name:unit,exact:true})});assert.equal(await row.count(),1);
 await expect(row.locator('td').nth(5)).toHaveText(total);
 }
 evidence.exactProvisionCases=true;
 if(width===1600){await page.emulateMedia({media:'print'});await page.pdf({path:`${output}/provision-impresion.pdf`,landscape:true,printBackground:true});await page.emulateMedia({media:'screen'});}
}evidence.views.push({view,width});await page.screenshot({path:`${output}/${view}-${width}.png`,fullPage:true});}}
 await page.setViewportSize({width:1600,height:1000});await page.goto('http://localhost:3448/recibos?section=borradores');await page.getByRole('button',{name:/QA físico/}).first().click();await expect(page.getByRole('button',{name:'Ver cálculos',exact:true})).toHaveCount(1);await page.getByRole('button',{name:'Ver cálculos',exact:true}).click();await expect(page.getByRole('dialog')).toBeVisible();await page.screenshot({path:`${output}/recibo-calculos.png`,fullPage:true});
 for(const [view,path] of [['provision',`/api/matriz-operativa/mercado.xlsx?date=${provisionDate}`],['compras','/api/ingresos/compras-almacen.xlsx?date=2026-12-17']]){const r=await page.request.get('http://localhost:3448'+path);assert.equal(r.status(),200);const buffer=await r.body();const book=new ExcelJS.Workbook();await book.xlsx.load(buffer);writeFileSync(`${output}/${view}.xlsx`,buffer);evidence[view+'Excel']=book.worksheets.map(s=>s.name);if(view==='provision')assert.equal(book.worksheets.length,1);}
 const receiptId=sql("select receipt_id from qb_receipt_lines where product_name_snapshot='QA PIMENTÓN DOS BASES' order by created_at desc limit 1");
 const response=await page.request.get(`http://localhost:3448/recibos/${receiptId}/excel?copia=interna`);assert.equal(response.status(),200);
 const rb=await response.body(),book=new ExcelJS.Workbook();await book.xlsx.load(rb);assert.equal(book.worksheets[0].getCell('M5').value,112.5);writeFileSync(`${output}/recibo-interno.xlsx`,rb);evidence.receiptCostPerArroba=112.5;
 sql(`update profiles set role='supervisor' where id='${data.user.id}'`);
 await page.goto('http://localhost:3448/recibos');await expect(page.getByRole('button',{name:'Ver cálculos',exact:true})).toHaveCount(0);
 const restricted=await page.request.get(`http://localhost:3448/recibos/${receiptId}/excel?copia=interna`);assert.ok([403,404].includes(restricted.status()));
 await page.goto('http://localhost:3448/ingresos/compras-almacen?date=2026-12-17');await expect(page.locator('main').first()).toBeVisible();evidence.supervisorFinancialRestrictions=true;
 sql(`update profiles set role='administrador' where id='${data.user.id}'`);
 assert.deepEqual(evidence.runtimeErrors,[]);writeFileSync(`${output}/evidencia.json`,JSON.stringify(evidence,null,2));console.log('PASS authenticated purchase KG persistence, unique provision table, receipt dialog, Excel, four widths');
}finally{await browser?.close();spawnSync('taskkill',['/PID',String(server.pid),'/T','/F'],{stdio:'ignore',windowsHide:true});}
