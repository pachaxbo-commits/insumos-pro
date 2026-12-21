from pathlib import Path
import subprocess
from datetime import datetime,timezone
c="supabase_db_qb-pr33-qa-147";db="qb_operativas153_integrity_"+datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S")
r=subprocess.run(["docker","exec",c,"psql","-U","postgres","-At","-c","select 1 from pg_database where datname='"+db+"'"],capture_output=True,text=True)
if r.stdout.strip():raise SystemExit("Use a fresh QA database name; no resets")
subprocess.run(["docker","exec",c,"createdb","-U","postgres","-T","qb_pr36_backup_verify_20261219",db],check=True)
pre="""create temporary table before_rows(table_name text,row_value jsonb);
do $$declare t record;begin for t in select schemaname,tablename from pg_tables where schemaname in ('public','private') loop execute format('insert into before_rows select %L,to_jsonb(r)-''physical_inventory_unit_id''-''source_inventory_adjustment_id''-''inventory_adjustment_id'' from %I.%I r',t.schemaname||'.'||t.tablename,t.schemaname,t.tablename);end loop;end $$;
"""
post="""do $$declare t record; changed bigint;begin for t in select distinct table_name from before_rows loop execute format('select count(*) from ((select row_value from before_rows where table_name=%L except all select to_jsonb(r)-''physical_inventory_unit_id''-''source_inventory_adjustment_id''-''inventory_adjustment_id'' from %s r) union all (select to_jsonb(r)-''physical_inventory_unit_id''-''source_inventory_adjustment_id''-''inventory_adjustment_id'' from %s r except all select row_value from before_rows where table_name=%L)) changes',t.table_name,t.table_name,t.table_name,t.table_name) into changed;if changed<>0 then raise exception 'Historical data changed: %',t.table_name;end if;end loop;raise notice 'PASS complete restored Production schema: all pre-existing public/private column values and row multiplicities unchanged';end $$;
"""
migrations="\n".join(Path("supabase/migrations",name).read_text(encoding="utf-8") for name in ["20261217100000_qb_inventory_physical_basis.sql","20261219230000_qb_physical_inventory_operational_contracts.sql"])
sql=pre+migrations+"\n"+migrations+"\n"+post
r=subprocess.run(["docker","exec","-i",c,"psql","-U","postgres","-d",db,"-v","ON_ERROR_STOP=1"],input=sql,capture_output=True,text=True,encoding="utf-8")
Path("docs/qa-pr36-cierre/restauracion-integridad.txt").write_bytes((r.stdout+r.stderr).encode("utf-8"));print(r.stderr);assert r.returncode==0
