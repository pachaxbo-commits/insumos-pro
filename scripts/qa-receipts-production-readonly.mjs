import {spawnSync} from 'node:child_process';import {readFileSync,writeFileSync} from 'node:fs';import {join,resolve} from 'node:path';
const workdir=join(process.env.TEMP,'qb-pr33-production-readonly');if(readFileSync(join(workdir,'supabase','.temp','project-ref'),'utf8').trim()!=='tekfwbhvqtojpfqusosg')throw Error('Wrong project');
const query=`begin transaction read only;
select current_setting('transaction_read_only') read_only,(select count(*) from supabase_migrations.schema_migrations) migrations,
coalesce(jsonb_agg(row_to_json(c)),'[]') cases from (
select left(l.id::text,8) id_prefix,l.product_name_snapshot product,l.base_unit_symbol,l.delivered_base_quantity,l.commercial_quantity_snapshot,l.commercial_unit_label_snapshot,l.actual_weight_kg,l.cost_base_unit_snapshot,l.cost_total_precise,l.sale_total_precise,d.code dimension,
s.source_kind,s.source_label,s.source_quantity,s.base_quantity,s.conversion_factor_to_base,(s.product_presentation_id is not null) presentation_proof
from qb_receipt_lines l left join qb_units u on u.id=l.base_unit_id left join qb_unit_dimensions d on d.id=u.dimension_id left join qb_conversion_snapshots s on s.id=l.conversion_snapshot_id
where upper(l.product_name_snapshot) in ('PAPA HOLANDESA GRANDE','PAPA HOLANDESA MEDIANA','PIMENTON ROJO','PIMENTÓN ROJO','TOMATE','NARANJA') order by l.created_at desc limit 25)c;
commit;`;
const file=resolve('docs/qa-correcciones-20261217/recibos-production-readonly.sql');writeFileSync(file,query);
const r=spawnSync(process.execPath,['node_modules/supabase/dist/supabase.js','db','query','--linked','--workdir',workdir,'--file',file],{encoding:'utf8',maxBuffer:4*1024*1024});if(r.status)throw Error(r.stderr);const rows=JSON.parse(r.stdout).rows;writeFileSync('docs/qa-correcciones-20261217/recibos-production-readonly.json',JSON.stringify(rows,null,2));console.log(JSON.stringify({readOnly:rows[0].read_only,migrations:rows[0].migrations,cases:rows[0].cases.length}));
