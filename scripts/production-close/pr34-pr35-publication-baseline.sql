-- Only run through the project-ref checked runner. No personal rows are returned.
begin transaction read only;
set local statement_timeout='30s';
select jsonb_build_object(
 'readOnly',current_setting('transaction_read_only'),
 'migrations',(select jsonb_agg(jsonb_build_object('version',version,'name',name) order by version) from supabase_migrations.schema_migrations),
 'contracts',(select jsonb_agg(jsonb_build_object('name',p.oid::regprocedure::text,'definitionMd5',md5(pg_get_functiondef(p.oid)),'acl',p.proacl::text) order by p.oid::regprocedure::text)
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','private') and p.proname in
 ('create_qb17_internal_catalog_order_with_date','create_qb_internal_order_once','admin_update_qb_internal_order','admin_update_qb_internal_order_after_preparation',
 'create_qb_measured_warehouse_purchase_draft','update_qb_warehouse_purchase_draft','rectify_qb_warehouse_purchase','confirm_qb_warehouse_purchase_draft',
 'require_measured_warehouse_purchase_before_stock','remember_qb_commercial_unit','ensure_qb_order_commercial_unit','save_qb_internal_order_commercial')),
 'protected',(select jsonb_object_agg(name,jsonb_build_object('count',(xpath('/table/row/n/text()',q))[1]::text,'hash',(xpath('/table/row/h/text()',q))[1]::text))
 from (select name,query_to_xml(format('select count(*) n,md5(coalesce(string_agg(to_jsonb(t)::text,'''' order by to_jsonb(t)::text),'''')) h from public.%I t',name),true,false,'') q
 from unnest(array['products','qb_units','qb_product_unit_settings','qb_product_presentations','qb_product_allowed_units','qb_orders','qb_order_items',
 'qb_merchandise_receipt_lines','inventory_movements','inventory_lots','inventory_lot_consumptions','qb_receipts','qb_receipt_lines']) name) hashes)
) as baseline;
commit;
