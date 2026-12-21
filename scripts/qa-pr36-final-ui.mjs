import {readFileSync,writeFileSync,mkdirSync,existsSync} from 'node:fs';
import {spawnSync,spawn} from 'node:child_process';
import {join} from 'node:path';
import {randomUUID,randomBytes} from 'node:crypto';
import {createClient} from '@supabase/supabase-js';
import {chromium,expect} from '@playwright/test';
import ExcelJS from 'exceljs';
import assert from 'node:assert/strict';
const container='supabase_db_qb-pr33-qa-147',output='docs/qa-pr36-cierre';mkdirSync(output,{recursive:true});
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
const purchaseDate=sql("select (now() at time zone 'America/La_Paz')::date");
sql(readFileSync('supabase/tests/qb_physical_inventory_basis_rollback.sql','utf8').replace(/rollback;\s*$/i,'commit;'));
sql(readFileSync('supabase/tests/qb_physical_operations_complete_rollback.sql','utf8').replace(/rollback;\s*$/i,'commit;'));
const product=randomUUID(),name='QA PIMENTÓN CARGAR KG '+product.slice(0,6);
const kg=sql("select id from qb_units where code='kg'"),unit=sql("select id from qb_units where code='unidad'");
sql(`insert into products(id,name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable) values('${product}','${name}',5,0,0,100,true,true);insert into qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,is_qb_active) values('${product}','${unit}','${unit}','${unit}',true);`);
if(existsSync('.env')||existsSync('.env.local'))throw Error('QA must not load an env file');
const qaEnvironment={...process.env,NEXT_PUBLIC_SUPABASE_URL:local.API_URL,NEXT_PUBLIC_SUPABASE_ANON_KEY:local.ANON_KEY,SUPABASE_SERVICE_ROLE_KEY:'',NEXT_PUBLIC_SITE_URL:'http://localhost:3448'};
const qaBuild=spawnSync(process.execPath,['node_modules/next/dist/bin/next','build','--webpack'],{env:qaEnvironment,encoding:'utf8',maxBuffer:16*1024*1024,windowsHide:true});writeFileSync(`${output}/build-qa-optimizado.txt`,qaBuild.stdout+qaBuild.stderr);assert.equal(qaBuild.status,0,'QA optimized build failed');
const server=spawn(process.execPath,['node_modules/next/dist/bin/next','start','--port','3448'],{env:qaEnvironment,stdio:'ignore',windowsHide:true});
let browser;const evidence={mode:'optimized-next-start',runtimeErrors:[],views:[]};
try{
 for(let i=0;i<120;i++){try{if((await fetch('http://localhost:3448/login')).ok)break;}catch{}await new Promise(r=>setTimeout(r,500));}
 browser=await chromium.launch({headless:true,channel:'chrome'});const page=await browser.newPage({viewport:{width:1600,height:1000}});page.on('pageerror',e=>evidence.runtimeErrors.push({message:e.message,url:page.url(),stack:e.stack}));
 await page.goto('http://localhost:3448/login');await page.locator('[name=email]').fill(email);await page.locator('[name=password]').fill(password);await page.getByRole('button',{name:/Ingresar|Iniciar/i}).click();await page.waitForURL(u=>!u.pathname.includes('/login'));
 await page.goto(`http://localhost:3448/ingresos/compras-almacen?date=${purchaseDate}`);
 await page.getByRole('button',{name:'+ Agregar fila',exact:true}).click();await page.getByRole('button',{name:'Seleccionar producto…',exact:true}).click();await page.getByRole('dialog').getByRole('textbox').fill(name);await page.getByRole('option',{name,exact:true}).click();
 await expect(page.getByLabel('Peso adicional fila 1',{exact:true})).toHaveCount(0);
 await page.getByLabel('Unidad de compra fila 1',{exact:true}).selectOption('commercial:SACO');
 await page.getByLabel('Cantidad fila 1',{exact:true}).fill('2');await page.getByLabel('Precio unitario fila 1',{exact:true}).fill('225');await page.getByLabel('Unidad física fila 1',{exact:true}).selectOption(kg);await page.getByLabel('Cantidad física fila 1',{exact:true}).fill('45');
 await page.screenshot({path:`${output}/pimenton-saco-kg-nuevo.png`,fullPage:true});
 await page.getByRole('button',{name:'Guardar borrador',exact:true}).click();await expect(page.getByLabel('Cantidad efectiva para '+name,{exact:true})).toHaveValue('45',{timeout:45000});
 await page.reload();await expect(page.getByLabel('Cantidad efectiva para '+name,{exact:true})).toHaveValue('45');
 const stored=JSON.parse(sql(`select row_to_json(t) from(select source_quantity,source_label,base_quantity,base_unit_symbol,physical_inventory_unit_id from qb_merchandise_receipt_lines where product_id='${product}')t`));assert.equal(stored.base_unit_symbol,'KG');assert.equal(Number(stored.base_quantity),45);evidence.purchase=stored;
 await page.screenshot({path:`${output}/pimenton-borrador-recargado.png`,fullPage:true});
 sql(`begin;select set_config('request.jwt.claim.sub','${data.user.id}',true);select confirm_qb_warehouse_purchase_draft((select receipt_id from qb_merchandise_receipt_lines where product_id='${product}'));commit;`);
 await page.goto('http://localhost:3448/stock');await page.getByPlaceholder('Buscar producto o categoría…').fill(name);
 await page.getByRole('button',{name:'Ajustar stock de '+name,exact:true}).click();
 await page.getByLabel('Unidad del saldo',{exact:true}).selectOption(kg);const adjustDialog=page.getByRole('dialog');
 await adjustDialog.locator('select[name=movement_type]').selectOption('ajuste');await page.getByLabel('Stock contado',{exact:true}).fill('44');
 await adjustDialog.getByRole('button',{name:'Confirmar movimiento',exact:true}).click();await expect(adjustDialog.getByText('Movimiento registrado correctamente.',{exact:true})).toBeVisible();
 assert.equal(Number(sql(`select private.qb_physical_stock('${product}','${kg}')`)),44);assert.equal(Number(sql(`select stock_current from products where id='${product}'`)),5);
 await page.screenshot({path:`${output}/ajuste-kg-sin-mezclar-unidades.png`,fullPage:true});await page.keyboard.press('Escape');evidence.manualPhysicalAdjustment={kg:44,originalUnit:5};
 await page.goto('http://localhost:3448/reportes');await expect(page.getByRole('heading',{name:'Reportes por sede'})).toBeVisible();await page.screenshot({path:`${output}/reportes-sede.png`,fullPage:true});
 const kr=await page.request.get(`http://localhost:3448/api/stock/kardex.xlsx?product=${product}`);assert.equal(kr.status(),200);const kb=await kr.body(),kw=new ExcelJS.Workbook();await kw.xlsx.load(kb);const unitsInSummary=[];kw.getWorksheet('Resumen por producto').eachRow((row,n)=>{if(n>1)unitsInSummary.push(row.getCell(2).value);});assert.ok(unitsInSummary.includes('KG'));writeFileSync(`${output}/kardex-unidad.xlsx`,kb);evidence.kardexPhysicalUnits=unitsInSummary;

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
 for(const [view,path] of [['provision',`/api/matriz-operativa/mercado.xlsx?date=${provisionDate}`],['compras',`/api/ingresos/compras-almacen.xlsx?date=${purchaseDate}`]]){const r=await page.request.get('http://localhost:3448'+path);assert.equal(r.status(),200);const buffer=await r.body();const book=new ExcelJS.Workbook();await book.xlsx.load(buffer);writeFileSync(`${output}/${view}.xlsx`,buffer);evidence[view+'Excel']=book.worksheets.map(s=>s.name);if(view==='provision')assert.equal(book.worksheets.length,1);}
 const receiptId=sql("select receipt_id from qb_receipt_lines where product_name_snapshot='QA PIMENTÓN DOS BASES' order by created_at desc limit 1");
 const response=await page.request.get(`http://localhost:3448/recibos/${receiptId}/excel?copia=interna`);assert.equal(response.status(),200);
 const rb=await response.body(),book=new ExcelJS.Workbook();await book.xlsx.load(rb);assert.equal(book.worksheets[0].getCell('M5').value,112.5);writeFileSync(`${output}/recibo-interno.xlsx`,rb);evidence.receiptCostPerArroba=112.5;
 await page.keyboard.press('Escape');await page.goto('http://localhost:3448/recibos?section=borradores');await page.getByRole('button',{name:/QA integral/}).first().click();
 for(const commercialUnit of ['ARROBA','KG']){
  const sample=JSON.parse(sql(`select row_to_json(t) from(select l.receipt_id,r.receipt_number from qb_receipt_lines l join qb_receipts r on r.id=l.receipt_id where l.product_name_snapshot='QA ARROBA SIN NUEVO PESAJE' and l.commercial_unit_label_snapshot='${commercialUnit}' order by l.created_at desc limit 1)t`));
  const heading=page.getByRole('heading',{name:'QA integral · '+sample.receipt_number,exact:true});const header=heading.locator('..').locator('..');const workspace=header.locator('..');
  await expect(workspace.getByText(/90,00/).first()).toBeVisible();await expect(workspace.getByText(/112,50/).first()).toBeVisible();
  await header.getByRole('button',{name:'Ver cálculos',exact:true}).click();const dialog=page.getByRole('dialog');await expect(dialog.getByText(commercialUnit==='ARROBA'?'Costo total ÷ ARROBAS entregadas':'Costo total ÷ cantidad física × factor por arroba',{exact:true})).toBeVisible();await expect(dialog.getByText(/90,00/).first()).toBeVisible();await expect(dialog.getByText(/112,50/).first()).toBeVisible();
  await page.screenshot({path:`${output}/referencia-${commercialUnit}-sin-nuevo-pesaje.png`,fullPage:true});await page.keyboard.press('Escape');
  const rr=await page.request.get(`http://localhost:3448/recibos/${sample.receipt_id}/excel?copia=interna`);assert.equal(rr.status(),200);const bb=await rr.body(),ww=new ExcelJS.Workbook();await ww.xlsx.load(bb);assert.equal(ww.worksheets[0].getCell('M5').value,90);assert.equal(ww.worksheets[0].getCell('N5').value,112.5);writeFileSync(`${output}/referencia-${commercialUnit}.xlsx`,bb);
 }
 evidence.referencesWithoutAdditionalWeighing={units:['ARROBA','KG'],costPerArroba:90,salePerArroba:112.5,tableDialogExcelMatch:true};
 sql(`update profiles set role='supervisor' where id='${data.user.id}'`);
 await page.goto('http://localhost:3448/recibos');await expect(page.getByRole('button',{name:'Ver cálculos',exact:true})).toHaveCount(0);
 const restricted=await page.request.get(`http://localhost:3448/recibos/${receiptId}/excel?copia=interna`);assert.ok([403,404].includes(restricted.status()));
 await page.goto(`http://localhost:3448/ingresos/compras-almacen?date=${purchaseDate}`);await expect(page.locator('main').first()).toBeVisible();evidence.supervisorFinancialRestrictions=true;
 sql(`update profiles set role='administrador' where id='${data.user.id}'`);
 assert.deepEqual(evidence.runtimeErrors,[]);writeFileSync(`${output}/evidencia.json`,JSON.stringify(evidence,null,2));console.log('PASS authenticated purchase KG persistence, unique provision table, receipt dialog, Excel, four widths');
}finally{await browser?.close();spawnSync('taskkill',['/PID',String(server.pid),'/T','/F'],{stdio:'ignore',windowsHide:true});}
