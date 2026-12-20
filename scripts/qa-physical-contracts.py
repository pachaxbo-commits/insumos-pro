from pathlib import Path
import subprocess,json,re
c="supabase_db_qb-pr33-qa-147"
def query(db,sql):
 r=subprocess.run(["docker","exec",c,"psql","-U","postgres","-d",db,"-At","-c",sql],capture_output=True,text=True,encoding="utf-8");assert r.returncode==0,r.stderr;return r.stdout.strip()
qa=query("postgres","select datname from pg_database where datname like 'qb_operativas153_integrity_20%' order by datname desc limit 1")
q="""select jsonb_object_agg(n.nspname||'.'||p.proname||'('||oidvectortypes(p.proargtypes)||')',jsonb_build_object('body',md5(pg_get_functiondef(p.oid)),'result',pg_get_function_result(p.oid),'acl',p.proacl::text,'definer',p.prosecdef,'config',p.proconfig,'authenticated',has_function_privilege('authenticated',p.oid,'EXECUTE'),'anon',has_function_privilege('anon',p.oid,'EXECUTE'))) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','private') and p.prokind='f'"""
before=json.loads(query("qb_pr36_backup_verify_20261219",q));after=json.loads(query(qa,q))
expected={m.lower() for m in re.findall(r"create or replace function\s+([a-z0-9_.]+)","\n".join(Path("supabase/migrations",name).read_text(encoding="utf-8") for name in ["20261217100000_qb_inventory_physical_basis.sql","20261219230000_qb_physical_inventory_operational_contracts.sql"]),re.I)}
changed=[]
for key,a in before.items():
 b=after[key];assert {k:v for k,v in a.items() if k!="body"}=={k:v for k,v in b.items() if k!="body"},key
 if a["body"]!=b["body"]:
  assert key.split("(")[0] in expected,key;changed.append(key)
new=[key for key in after if key not in before]
assert all(not after[key]["anon"] for key in new)
assert all(not after[key]["authenticated"] for key in new if key.startswith("private."))
r={"baselineContracts":len(before),"qaContracts":len(after),"preservedContracts":True,"changedBodies":changed,"newFunctions":new,"newAnonymousAccess":False,"privateHelpersExposed":False}
Path("docs/qa-pr36-cierre/contratos-rpc.json").write_bytes(json.dumps(r,indent=2).encode("utf-8"));print(json.dumps({"contracts":len(before),"bodyChanges":len(changed),"new":len(new),"permissionsPreserved":True}))
