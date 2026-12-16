import {readFileSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import assert from 'node:assert/strict';
const container='supabase_db_qb-pr33-qa-147';
const migration=readFileSync('supabase/migrations/20261216100000_qb_previous_customer_sale_reference.sql','utf8');
function run(sql){const result=spawnSync('docker',['exec','-i',container,'psql','-U','postgres','-d','postgres','-v','ON_ERROR_STOP=1'],{input:sql,encoding:'utf8'});process.stdout.write(result.stdout);process.stderr.write(result.stderr);assert.equal(result.status,0);}
for(let i=0;i<2;i++)run(migration);
const fixture=readFileSync('supabase/tests/qb_fifo_oldest_lot_rollback.sql','utf8');
const fragment=readFileSync('supabase/tests/qb_meeting_sales_history_fragment.sql','utf8');
run(fixture.replace(/rollback;\s*$/i,()=>fragment+'\nrollback;').replaceAll('qa_weight','qa_weight_rollback').replaceAll('qa_kg','qa_kg_rollback').replaceAll('qa_arroba','qa_arroba_rollback').replaceAll('@example.invalid','@rollback.invalid').replaceAll('QB-QA-001','QB-QA-ROLLBACK001').replaceAll('HISTORY-QA','HISTORY-ROLLBACK').replaceAll('qa-delivery-','qa-rollback-delivery-'));
