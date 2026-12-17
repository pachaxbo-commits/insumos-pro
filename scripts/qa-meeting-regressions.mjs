import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';
const sql=readFileSync('supabase/tests/qb_delivery_undo_rollback.sql','utf8').replace('begin;',()=>`begin;
do $fixture$ declare actor uuid:=gen_random_uuid(); begin
insert into auth.users(id,email) values(actor,'qa-inventory-'||actor||'@qa.invalid');
insert into profiles(id,role,is_active) values(actor,'inventario',true);
end $fixture$;`);
const r=spawnSync('docker',['exec','-i','supabase_db_qb-pr33-qa-147','psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],{input:sql,encoding:'utf8'});
process.stdout.write(r.stdout);process.stderr.write(r.stderr);assert.equal(r.status,0);
