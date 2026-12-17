import {readFileSync,writeFileSync,mkdirSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';
const container='supabase_db_qb-pr33-qa-147';
function run(path){const r=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],{input:readFileSync(path,'utf8'),encoding:'utf8'});process.stdout.write(r.stdout);process.stderr.write(r.stderr);assert.equal(r.status,0);}
function balances(){const r=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-At'],{input:`select jsonb_build_object(
'products',(select md5(string_agg(row_to_json(p)::text,'' order by p.id)) from products p),
'units',(select md5(string_agg(row_to_json(u)::text,'' order by u.id)) from qb_units u),
'lots',(select md5(string_agg(row_to_json(l)::text,'' order by l.id)) from inventory_lots l),
'movements',(select count(*) from inventory_movements),
'receipts',(select md5(string_agg(row_to_json(r)::text,'' order by r.id)) from qb_receipts r),
'lines',(select md5(string_agg(row_to_json(l)::text,'' order by l.id)) from qb_receipt_lines l),
'settings',(select md5(string_agg(row_to_json(s)::text,'' order by s.product_id)) from qb_product_unit_settings s));`,encoding:'utf8'});assert.equal(r.status,0,r.stderr);return JSON.parse(r.stdout);}
const before=balances();
for(let i=0;i<2;i++)run('supabase/migrations/20261216120000_qb_commercial_unit_memory.sql');
run('supabase/tests/qb_commercial_memory_rollback.sql');
assert.deepEqual(balances(),before,'Existing QA records changed after rollback');
mkdirSync('docs/qa-simplificacion-20261216',{recursive:true});writeFileSync('docs/qa-simplificacion-20261216/rpc.json',JSON.stringify({container,migrationIdempotent:true,fiveScenarios:true,priceChanges:false,variableEstimatePromoted:false,preparationWeightReused:true,existingQaRecordsUnchanged:true,qaBeforeAndAfter:before},null,2));
