import {readFileSync,writeFileSync,mkdirSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';
const container='supabase_db_qb-pr33-qa-147';
function run(path){const r=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],{input:readFileSync(path,'utf8'),encoding:'utf8'});process.stdout.write(r.stdout);process.stderr.write(r.stderr);assert.equal(r.status,0);}
function query(input){const r=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1','-At'],{input,encoding:'utf8'});assert.equal(r.status,0,r.stderr);return JSON.parse(r.stdout.trim());}
const originalFunctions=`select jsonb_object_agg(p.oid::regprocedure::text,jsonb_build_object('body',md5(p.prosrc),'acl',p.proacl::text,'config',p.proconfig))
from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','private') and p.proname ~ '(qb|fifo|inventory)'
and p.proname not in ('update_qb_warehouse_purchase_draft','rectify_qb_confirmed_warehouse_purchase','create_qb_measured_warehouse_purchase_draft','get_qb_purchase_documented_weights');`;
const contracts=`select jsonb_object_agg(p.oid::regprocedure::text,jsonb_build_object('acl',p.proacl::text,'config',p.proconfig,'owner',p.proowner,'definer',p.prosecdef,'result',pg_get_function_result(p.oid)))
from pg_proc p where p.proname in ('create_qb_warehouse_purchase_draft','update_qb_warehouse_purchase_draft','rectify_qb_confirmed_warehouse_purchase');`;
const balances=`select jsonb_build_object('products',(select count(*) from products),'stock',(select sum(stock_current) from products),
'lots',(select count(*) from inventory_lots),'remaining',(select sum(remaining_quantity) from inventory_lots),
'consumptions',(select count(*) from inventory_lot_consumptions),'movements',(select count(*) from inventory_movements),
'receipts',(select count(*) from qb_receipts),'purchases',(select count(*) from qb_merchandise_receipt_lines),
'lines_hash',(select md5(string_agg(row_to_json(l)::text,'' order by l.id)) from qb_receipt_lines l),
'audits',(select count(*) from audit_logs));`;
const unchanged=query(originalFunctions),priorContracts=query(contracts),before=query(balances);
for(let i=0;i<2;i++)run('supabase/migrations/20261216110000_qb_purchase_measured_capture.sql');
run('supabase/tests/qb_measured_capture_rollback.sql');
run('supabase/tests/qb_measured_fifo_receipt_rollback.sql');
assert.deepEqual(query(originalFunctions),unchanged,'Unrelated RPC definitions or ACLs changed');
assert.deepEqual(query(contracts),priorContracts,'Original purchase contracts or ACLs changed');
assert.deepEqual(query(balances),before,'Rollback tests changed pre-existing QA business data');
mkdirSync('docs/qa-reunion-20261216',{recursive:true});
writeFileSync('docs/qa-reunion-20261216/measured-rpc-evidence.json',JSON.stringify({container,unchangedFunctionCount:Object.keys(unchanged).length,originalPurchaseContracts:priorContracts,qaBalancesBeforeAndAfter:before,idempotentMigration:true,fullRpcTestsPassed:true},null,2));
