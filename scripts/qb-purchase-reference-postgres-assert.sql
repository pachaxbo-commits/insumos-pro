-- Smoke contract: real PostgreSQL migration execution, idempotence, ACL/body preservation.
do $assert$
declare r record; v_result numeric; v_expected_body text;
begin
 for r in select old.*, proc.prosrc as new_body, proc.proacl as new_acl,
   proc.prosecdef as new_security, proc.proconfig as new_config
   from public.qa_reference_before old join pg_proc proc using(oid)
 loop
   v_expected_body := replace(r.prosrc, '(v_factor * v_base_unit.conversion_factor_to_base)',
     '(v_source_unit.conversion_factor_to_base * (case when ' ||
     case when r.proname='create_qb_warehouse_purchase_draft' then 'v_kind' else 'v_source_kind' end ||
     ' = ''product_presentation'' then v_presentation.conversion_factor_to_base else 1 end))');
   if r.new_body is distinct from v_expected_body or r.proacl is distinct from r.new_acl
     or r.prosecdef is distinct from r.new_security or r.proconfig is distinct from r.new_config then
     raise exception 'Body, security settings or ACL changed unexpectedly: %', r.proname;
   end if;
   execute format('select public.%I(270,''product_presentation'',1,22.5,20,11.25)',r.proname) into v_result;
   if v_result <> 135 then raise exception 'Fixed CAJA reference mixed with measured inventory: %',v_result; end if;
   execute format('select public.%I(12.4,''universal_unit'',1,1,0.8,11.25)',r.proname) into v_result;
   if v_result <> 139.5 then raise exception 'KG reference mixed with measured inventory: %',v_result; end if;
   execute format('select public.%I(225,''universal_unit'',11.25,1,10,1)',r.proname) into v_result;
   if v_result <> 20 then raise exception 'ARROBA reference mixed with measured inventory: %',v_result; end if;
 end loop;
end;
$assert$;
