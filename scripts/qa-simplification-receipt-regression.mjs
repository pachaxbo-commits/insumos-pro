import {readFileSync,writeFileSync,mkdirSync,existsSync} from 'node:fs';
import {spawnSync,spawn} from 'node:child_process';
import {join} from 'node:path';
import {randomUUID,randomBytes} from 'node:crypto';
import {createClient} from '@supabase/supabase-js';
import {chromium,expect} from '@playwright/test';
import ExcelJS from 'exceljs';
import assert from 'node:assert/strict';
const container='supabase_db_qb-pr33-qa-147',output='docs/qa-simplificacion-20261216/regresion-recibos';mkdirSync(output,{recursive:true});
function sql(input){const r=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-At'],{input,encoding:'utf8'});if(r.status)throw Error(r.stderr);return r.stdout.trim();}
const fixture=readFileSync('supabase/tests/qb_fifo_oldest_lot_rollback.sql','utf8');
const fragment=readFileSync('supabase/tests/qb_meeting_sales_history_fragment.sql','utf8');
if(sql("select count(*) from qb_receipts where receipt_number='HISTORY-QA-2'")==='0') {
 sql(fixture.replace(/rollback;\s*$/i,()=>"set local qb.qa.keep_draft='on';\n"+fragment+'\ncommit;').replaceAll('-0000-4000-','-0016-4000-'));

}
sql("update qb_units set is_base=false,symbol='KG QA',dimension_id=(select id from qb_unit_dimensions where code='peso') where id='00000000-0016-4000-8000-00000000b001';");
const receiptId=sql("select id from qb_receipts where status='borrador' and customer_account_id='00000000-0016-4000-8000-00000000c101' and receipt_number<>'HISTORY-QA-4' limit 1");
const status=spawnSync(process.execPath,['node_modules/supabase/dist/supabase.js','status','--workdir',join(process.env.TEMP,'qb-pr33-qa-147'),'--output','json'],{encoding:'utf8'});assert.equal(status.status,0);
const local=JSON.parse(status.stdout);assert.equal(local.API_URL,'http://127.0.0.1:56321');
const client=createClient(local.API_URL,local.ANON_KEY,{auth:{persistSession:false}});
const email=`meeting-${randomUUID()}@qa.invalid`,password=randomBytes(24).toString('base64url')+'!aA1';
const qaAdmin=createClient(local.API_URL,local.SERVICE_ROLE_KEY,{auth:{persistSession:false}});
const {data,error}=await qaAdmin.auth.admin.createUser({email,password,email_confirm:true});if(error)throw Error(error.message);
const login=await client.auth.signInWithPassword({email,password});if(login.error)throw Error(login.error.message);
sql(`insert into profiles(id,full_name,role,is_active) values('${data.user.id}','Admin QA reunión','administrador',true); notify pgrst,'reload schema';`);
if(existsSync('.env')||existsSync('.env.local'))throw Error('QA worktree must not contain env files');
const server=spawn(process.execPath,['node_modules/next/dist/bin/next','dev','--port','3446'],{env:{...process.env,NEXT_PUBLIC_SUPABASE_URL:local.API_URL,NEXT_PUBLIC_SUPABASE_ANON_KEY:local.ANON_KEY,SUPABASE_SERVICE_ROLE_KEY:'',NEXT_PUBLIC_SITE_URL:'http://localhost:3446'},stdio:'ignore',windowsHide:true});
let browser;const evidence={authenticated:true,runtimeErrors:[],viewports:[]};
try {
 for(let i=0;i<120;i++){try{if((await fetch('http://localhost:3446/login')).ok)break;}catch{}await new Promise(r=>setTimeout(r,500));}
 browser=await chromium.launch({headless:true,channel:'chrome'});const page=await browser.newPage({viewport:{width:1280,height:900}});
 page.on('pageerror',error=>evidence.runtimeErrors.push(error.message));
 await page.goto('http://localhost:3446/login');await page.locator('[name=email]').fill(email);await page.locator('[name=password]').fill(password);await page.getByRole('button',{name:/Ingresar|Iniciar/i}).click();await page.waitForURL(url=>!url.pathname.includes('/login'));
 await page.goto('http://localhost:3446/recibos?section=borradores');await page.getByRole('button',{name:/Restaurante QA/}).click();
 await expect(page.getByRole('button',{name:'Ver cálculo'})).toBeVisible();
 await expect(page.getByText(/Última venta a este cliente:.*240/)).toBeVisible();
 await page.reload();await page.getByRole('button',{name:/Restaurante QA/}).click();await expect(page.getByRole('button',{name:'Ver cálculo'})).toBeVisible();
 const before=sql(`select md5(row_to_json(r)::text) from qb_receipts r where id='${receiptId}'; select md5(string_agg(row_to_json(l)::text,'' order by id)) from qb_receipt_lines l where receipt_id='${receiptId}'; select sum(stock_current) from products; select sum(remaining_quantity) from inventory_lots;`);
 await page.getByRole('button',{name:'Ver cálculo'}).click();await expect(page.getByRole('dialog')).toBeVisible();
 await page.getByLabel('Simular sin guardar').check();await page.getByRole('dialog').getByRole('spinbutton').first().fill('20');await expect(page.getByText(/180,00 Bs/)).toBeVisible();
 await page.screenshot({path:`${output}/recibo-simulacion.png`,fullPage:true});await page.keyboard.press('Escape');
 assert.equal(sql(`select md5(row_to_json(r)::text) from qb_receipts r where id='${receiptId}'; select md5(string_agg(row_to_json(l)::text,'' order by id)) from qb_receipt_lines l where receipt_id='${receiptId}'; select sum(stock_current) from products; select sum(remaining_quantity) from inventory_lots;`),before);
 evidence.simulationUnchanged=true;
 for(const width of [390,768,1024,1280,1600]) {
  await page.setViewportSize({width,height:900});
  for(const [name,path] of [['recibo','/recibos?section=borradores'],['provision','/matriz-operativa/mercado'],['parametrizacion','/parametrizacion'],['compras','/ingresos/compras-almacen'],['matriz','/matriz-operativa'],['pedidos','/pedidos']]) {
   const navigation=await page.goto('http://localhost:3446'+path);assert.equal(navigation.status(),200);assert.ok(!page.url().includes('/login'));await expect(page.locator('main').first()).toBeVisible();if(name==='recibo')await page.getByRole('button',{name:/Restaurante QA/}).click();
   const size=await page.evaluate(()=>({viewport:innerWidth,scroll:document.documentElement.scrollWidth}));
   evidence.viewports.push({width,name,...size});
   await page.screenshot({path:`${output}/${name}-${width}.png`,fullPage:true});
  }
 }
 for(const [name,path] of [['provision','/api/matriz-operativa/mercado.xlsx?date=2026-12-16'],['recibo',`/recibos/${receiptId}/excel?copia=interna`]]) {
  const response=await page.request.get('http://localhost:3446'+path);assert.equal(response.status(),200);const buffer=await response.body();
  const book=new ExcelJS.Workbook();await book.xlsx.load(buffer);writeFileSync(`${output}/${name}-autenticado.xlsx`,buffer);
  evidence[name+'Export']={status:response.status(),sheets:book.worksheets.map(s=>s.name)};
 }
 assert.deepEqual(evidence.runtimeErrors,[]);writeFileSync(`${output}/ui-evidence.json`,JSON.stringify(evidence,null,2));console.log('PASS authenticated reload, simulation without persistence, six pages/five widths, real Excel endpoints');
}finally{await browser?.close();if(process.platform==='win32' && server.exitCode===null)spawnSync('taskkill',['/PID',String(server.pid),'/T','/F'],{stdio:'ignore',windowsHide:true});else server.kill();}
