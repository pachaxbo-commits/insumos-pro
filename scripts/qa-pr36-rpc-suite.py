from pathlib import Path
import subprocess,json,re
c='supabase_db_qb-pr33-qa-147'
def run(db,sql):return subprocess.run(['docker','exec','-i',c,'psql','-U','postgres','-d',db,'-v','ON_ERROR_STOP=1','-q','-At'],input=sql,capture_output=True,text=True,encoding='utf-8')
r=run('postgres',"select datname from pg_database where datname like 'qb_operativas153_integrity_20%' order by datname desc limit 1");db=r.stdout.strip();assert db.startswith('qb_operativas153_integrity_')
names=['classified_receipts_e2e_rollback.sql','qb_commercial_memory_rollback.sql','qb_commercial_quantity_sale_rollback.sql','qb_delivery_origin_contract_rollback.sql','qb_delivery_undo_rollback.sql','qb_entregador_admin_role_rollback.sql','qb_fifo_oldest_lot_rollback.sql','qb_measured_capture_rollback.sql','qb_measured_fifo_receipt_rollback.sql','qb_operational_matrix_acceptance_rollback.sql','qb_operational_matrix_workflow_rollback.sql','qb_receiving_presentation_rollback.sql','qb_safe_physical_unit_correction_rollback.sql','qb_site_sales_report_rollback.sql','qb_standard_presentation_rollback.sql','qb_unmeasured_commercial_purchase_rollback.sql','qb_warehouse_operating_expenses_rollback.sql','qb_warehouse_purchase_rectification_rollback.sql','qb_physical_inventory_basis_rollback.sql','qb_physical_operations_complete_rollback.sql']
results=[];logs=[]
for n in names:
 s=Path('supabase/tests',n).read_text(encoding='utf-8');assert re.search(r'rollback;\s*$',s,re.I),n
 r=run(db,s);record={'test':n,'pass':r.returncode==0,'exit':r.returncode};results.append(record);logs.append(n+'\n'+r.stdout+r.stderr);print(n,'PASS' if r.returncode==0 else r.stderr[-900:])
Path('docs/qa-pr36-cierre/rpc-integrales.json').write_bytes(json.dumps({'qaDatabase':db,'tests':results,'passed':sum(r['pass'] for r in results),'failed':sum(not r['pass'] for r in results)},indent=2).encode('utf-8'));Path('docs/qa-pr36-cierre/rpc-integrales.txt').write_bytes('\n'.join(logs).encode('utf-8'))
assert all(r['pass'] for r in results)
