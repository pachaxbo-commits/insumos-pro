import assert from 'node:assert/strict';
import {randomUUID,randomBytes} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {readFileSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {createClient} from '@supabase/supabase-js';

const container='supabase_db_qb-pr33-qa-147';
const path='docs/qa/purchase-reference-prices/final-qa/rpc-evidence.json';
const evidence=JSON.parse(readFileSync(path,'utf8'));
function sql(query){const r=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-At'],{input:query,encoding:'utf8'});if(r.status)throw new Error(r.stderr);return r.stdout.trim();}
assert.equal(Number(sql('select count(*) from supabase_migrations.schema_migrations;')),148);
const status=spawnSync(process.execPath,['node_modules/supabase/dist/supabase.js','status','--workdir',join(process.env.TEMP,'qb-pr33-qa-147'),'--output','json'],{encoding:'utf8'});
assert.equal(status.status,0);
const local=JSON.parse(status.stdout);assert.equal(local.API_URL,'http://127.0.0.1:56321');
const row=evidence.persistence.kg,fixed=evidence.persistence.fixed;
const update={p_line_id:row.id,p_expected_updated_at:row.updated_at,p_source_quantity:2,p_unit_cost:20,p_allowed_unit_id:row.allowed_unit_id,p_commercial_label:null,p_reference_unit_id:row.reference_unit_id,p_reference_price:225,p_reference_price_origin:'calculated',p_notes:row.notes,p_effective_quantity:null,p_effective_unit_id:null};
const create={p_receipt_date:evidence.persistence.kg.created_at.slice(0,10),p_product_id:row.product_id,p_allowed_unit_id:row.allowed_unit_id,p_source_kind:'universal_unit',p_source_unit_id:row.source_unit_id,p_product_presentation_id:null,p_source_label:'KG',p_source_quantity:2,p_base_unit_id:row.base_unit_id,p_base_unit_symbol:'KG',p_base_quantity:2,p_conversion_factor:1,p_unit_cost:20,p_total_cost:40,p_reference_unit_id:row.reference_unit_id,p_reference_price:225,p_reference_price_origin:'calculated',p_notes:'Forbidden QA call',p_dimension_code:'peso',p_snapshot:{fixture:'PR33 negative authorization'}};
const rect={p_line_id:fixed.id,p_expected_updated_at:fixed.updated_at,p_product_id:fixed.product_id,p_source_quantity:1,p_unit_cost:270,p_allowed_unit_id:fixed.allowed_unit_id,p_commercial_label:null,p_reference_unit_id:fixed.reference_unit_id,p_reference_price:135,p_reference_price_origin:'calculated',p_notes:fixed.notes,p_effective_quantity:20,p_effective_unit_id:fixed.base_unit_id,p_reason:'QA PR33 authorization rejection',p_idempotency_key:randomUUID()};
const digest=()=>sql("select md5(coalesce(jsonb_agg(to_jsonb(t) order by id)::text,'')) from public.qb_merchandise_receipt_lines t;");
const before=digest();
const anon=createClient(local.API_URL,local.ANON_KEY,{auth:{persistSession:false}});
const outsider=createClient(local.API_URL,local.ANON_KEY,{auth:{persistSession:false}});
const user=await outsider.auth.signUp({email:`pr33-outsider-${randomUUID()}@qa.invalid`,password:randomBytes(24).toString('base64url')+'!aA1'});
assert.equal(user.error,null);
sql(`insert into public.profiles(id,full_name,role,is_active) values ('${user.data.user.id}','PR33 forbidden role QA','ventas',true);`);
const rejected=[];
for(const [role,client] of [['anonymous',anon],['ventas',outsider]]){
 for(const [name,args] of [['create_qb_warehouse_purchase_draft',create],['update_qb_warehouse_purchase_draft',update],['rectify_qb_confirmed_warehouse_purchase',rect]]){
  const result=await client.rpc(name,args);assert.ok(result.error,`${role} must not execute ${name}`);rejected.push({role,rpc:name,rejected:true});
 }
 const read=await client.from('qb_merchandise_receipt_lines').select('id').eq('id',row.id);
 assert.ok(read.error||read.data.length===0,`${role} must not bypass purchase RLS`);
}
assert.equal(digest(),before);
const admin=evidence.persistence.historical.created_by;
// Simulate a consumed lot only inside a local transaction that always rolls back.
sql(`begin;
 update public.inventory_lots set remaining_quantity=remaining_quantity-1
 where source_receipt_movement_id in (select id from public.qb_merchandise_receipt_movements where line_id='${fixed.id}');
 select set_config('request.jwt.claim.sub','${admin}',true);
 do $test$ begin
   begin
     perform public.rectify_qb_confirmed_warehouse_purchase('${fixed.id}','${fixed.updated_at}','${fixed.product_id}',1,270,'${fixed.allowed_unit_id}',null,'${fixed.reference_unit_id}',135,'calculated','QA guard',20,'${fixed.base_unit_id}','QA PR33 consumed lot must reject','${randomUUID()}');
     raise exception 'Expected consumed lot rejection';
   exception when others then
     if position('QB_PURCHASE_FIFO_DEPENDENCY' in sqlerrm)=0 then raise; end if;
   end;
 end $test$;
 rollback;`);
sql(`begin;
 do $test$ begin
   begin
     update public.qb_warehouse_purchase_rectifications set reason='QA unauthorized audit change';
     raise exception 'Expected immutable audit rejection';
   exception when others then
     if position('QB_PURCHASE_RECTIFICATION_AUDIT_IMMUTABLE' in sqlerrm)=0 then raise; end if;
   end;
 end $test$;
 rollback;`);
assert.equal(digest(),before);
evidence.guards={rejected,RLS:true,consumedFifoLotRejected:true,rectificationAuditImmutable:true,allGuardFixturesRolledBack:true};
writeFileSync(path,JSON.stringify(evidence,null,2));
console.log('PASS: all three full RPCs reject anonymous/ventas, RLS enforced, consumed FIFO lot rejected, audit immutable; fixtures rolled back');
