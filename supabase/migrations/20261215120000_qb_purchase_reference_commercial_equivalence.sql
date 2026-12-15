-- Keep the established authentication, locks, audit, stock and FIFO bodies.
-- Only the calculated reference denominator changes: a fixed commercial unit
-- uses its configured factor, never the independently measured inventory ratio.
-- No purchase rows, stock, lots, receipt prices or historical snapshots are updated.
begin;
do $migration$
declare
  v_name text;
  v_oids oid[];
  v_definition text;
  v_old text := '(v_factor * v_base_unit.conversion_factor_to_base)';
  v_new text;
  v_kind text;
  v_count integer;
begin
  foreach v_name in array array[
    'create_qb_warehouse_purchase_draft',
    'update_qb_warehouse_purchase_draft',
    'rectify_qb_confirmed_warehouse_purchase'
  ] loop
    select array_agg(proc.oid) into v_oids
      from pg_proc proc join pg_namespace ns on ns.oid = proc.pronamespace
      where ns.nspname = 'public' and proc.proname = v_name;
    if coalesce(cardinality(v_oids), 0) <> 1 then
      raise exception 'Expected exactly one reviewed RPC for %', v_name;
    end if;
    v_definition := pg_get_functiondef(v_oids[1]);
    v_kind := case when v_name = 'create_qb_warehouse_purchase_draft' then 'v_kind' else 'v_source_kind' end;
    v_new := '(v_source_unit.conversion_factor_to_base * (case when ' || v_kind ||
      ' = ''product_presentation'' then v_presentation.conversion_factor_to_base else 1 end))';
    v_count := (length(v_definition) - length(replace(v_definition, v_old, ''))) / length(v_old);
    if v_count = 1 then
      execute replace(v_definition, v_old, v_new);
    elsif v_count = 0 and position(v_new in v_definition) > 0 then
      null; -- Idempotent re-run; do not alter other function statements or ACLs.
    else
      raise exception 'Unrecognized reference calculation in %; manual review required', v_name;
    end if;
  end loop;
end;
$migration$;
commit;
