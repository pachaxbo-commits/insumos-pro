import {writeFileSync,mkdirSync,existsSync} from 'node:fs';
import {spawnSync,spawn} from 'node:child_process';
import {join} from 'node:path';
import {randomUUID,randomBytes} from 'node:crypto';
import {createClient} from '@supabase/supabase-js';
import {chromium,expect} from '@playwright/test';
import assert from 'node:assert/strict';
const container='supabase_db_qb-pr33-qa-147',output='docs/qa-simplificacion-20261216';mkdirSync(output,{recursive:true});
function sql(input){const r=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-At'],{input,encoding:'utf8'});if(r.status)throw Error(r.stderr);return r.stdout.trim();}
const status=spawnSync(process.execPath,['node_modules/supabase/dist/supabase.js','status','--workdir',join(process.env.TEMP,'qb-pr33-qa-147'),'--output','json'],{encoding:'utf8'});assert.equal(status.status,0);
const local=JSON.parse(status.stdout);assert.equal(local.API_URL,'http://127.0.0.1:56321');
const client=createClient(local.API_URL,local.ANON_KEY,{auth:{persistSession:false}});
const email=`measured-${randomUUID()}@qa.invalid`,password=randomBytes(24).toString('base64url')+'!aA1';
const qaAdmin=createClient(local.API_URL,local.SERVICE_ROLE_KEY,{auth:{persistSession:false}});
const {data,error}=await qaAdmin.auth.admin.createUser({email,password,email_confirm:true});if(error)throw Error('Cannot create synthetic QA user: '+error.message);
const signedIn=await client.auth.signInWithPassword({email,password});if(signedIn.error)throw Error('Cannot authenticate synthetic QA user: '+signedIn.error.message);
sql(`insert into profiles(id,full_name,role,is_active) values('${data.user.id}','Admin QA medición','administrador',true); notify pgrst,'reload schema';`);



const product=sql("select id from products where name like 'QA SIMPLE SACO %' order by created_at desc limit 1"),name=sql(`select name from products where id='${product}'`);
const operationalDate=sql(`select operational_date from qb_orders where id=(select order_id from qb_order_items where product_id='${product}' limit 1)`);
if(existsSync('.env')||existsSync('.env.local'))throw Error('QA worktree must not contain env files');
const server=spawn(process.execPath,['node_modules/next/dist/bin/next','dev','--port','3448'],{env:{...process.env,NEXT_PUBLIC_SUPABASE_URL:local.API_URL,NEXT_PUBLIC_SUPABASE_ANON_KEY:local.ANON_KEY,SUPABASE_SERVICE_ROLE_KEY:'',NEXT_PUBLIC_SITE_URL:'http://localhost:3448'},stdio:'ignore',windowsHide:true});

let browser;
try {
 for(let i=0;i<120;i++){try{if((await fetch('http://localhost:3448/login')).ok)break;}catch{}await new Promise(r=>setTimeout(r,500));}
 browser=await chromium.launch({headless:true,channel:'chrome'});const page=await browser.newPage();const errors=[];page.on('pageerror',e=>errors.push(e.message));
 await page.goto('http://localhost:3448/login');await page.locator('[name=email]').fill(email);await page.locator('[name=password]').fill(password);await page.getByRole('button',{name:/Ingresar|Iniciar/i}).click();await page.waitForURL(url=>!url.pathname.includes('/login'));
 const captures=[];
 for(const width of [390,768,1024,1280,1600]) {await page.setViewportSize({width,height:1000});for(const [label,path] of [['compras','/ingresos/compras-almacen?date=2026-12-19'],['pedidos','/pedidos'],['matriz','/matriz-operativa?date='+operationalDate]]) {
  const response=await page.goto('http://localhost:3448'+path);assert.equal(response.status(),200);
  await expect(page.getByRole('heading',{name:label==='compras'?'Hoja de Compras para Almacén':label==='pedidos'?'Crear pedidos':'Preparación y entregas',exact:true})).toBeVisible();
  if(label==='pedidos')await expect(page.locator('#internal-customer')).toBeVisible({timeout:30000});
  if(label==='matriz'){await page.getByRole('button',{name:'Tabla',exact:true}).click();await expect(page.getByRole('row').filter({hasText:name}).first()).toBeVisible();}
  await page.evaluate(()=>window.scrollTo(0,0));assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
  await page.screenshot({path:`${output}/${label}-${width}.png`,fullPage:true});captures.push({page:label,width,http:response.status(),loaded:true});
 }}
 assert.deepEqual(errors,[]);writeFileSync(`${output}/responsive-loaded.json`,JSON.stringify({authenticated:true,captures,runtimeErrors:errors},null,2));console.log('PASS loaded forms and operational tables: fifteen responsive captures, HTTP 200 and no document overflow');
}finally{await browser?.close();if(process.platform==='win32' && server.exitCode===null)spawnSync('taskkill',['/PID',String(server.pid),'/T','/F'],{stdio:'ignore',windowsHide:true});else server.kill();}
