-- Run only against isolated local Supabase QA. All fixtures and stock changes roll back.
begin;

insert into auth.users (id, instance_id, aud, role, email)
values
  ('00000000-0000-4000-8000-00000000a701', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rectification-admin@example.invalid'),
  ('00000000-0000-4000-8000-00000000a702', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rectification-viewer@example.invalid'),
  ('00000000-0000-4000-8000-00000000c721', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'purchase-rectification-customer@example.invalid');
insert into public.profiles (id, role, is_active)
values
  ('00000000-0000-4000-8000-00000000a701', 'administrador', true),
  ('00000000-0000-4000-8000-00000000a702', 'ventas', true);

insert into public.qb_unit_dimensions (id, code, name, base_unit_code)
values ('00000000-0000-4000-8000-00000000d701', 'qa_rect_weight', 'QA peso rectificación', 'qa_rect_kg');
insert into public.qb_units (id, dimension_id, code, name, symbol, conversion_factor_to_base, is_base)
values
  ('00000000-0000-4000-8000-00000000b701', '00000000-0000-4000-8000-00000000d701', 'qa_rect_kg', 'KG rectificación', 'KG', 1, true),
  ('00000000-0000-4000-8000-00000000b702', '00000000-0000-4000-8000-00000000d701', 'qa_rect_arroba', 'ARROBA rectificación', '@', 10, false);
insert into public.products (id, name, stock_current, stock_minimum, purchase_price, sale_price)
values ('00000000-0000-4000-8000-00000000c701', 'Producto QA rectificación', 0, 0, 0, 0);
insert into public.qb_product_unit_settings
  (product_id, base_unit_id, base_inventory_unit_id, base_price_unit_id, is_qb_active)
values ('00000000-0000-4000-8000-00000000c701', '00000000-0000-4000-8000-00000000b701',
  '00000000-0000-4000-8000-00000000b701', '00000000-0000-4000-8000-00000000b702', true);
insert into public.qb_product_allowed_units (id, product_id, usage_context, unit_id, is_default)
values ('00000000-0000-4000-8000-00000000b711', '00000000-0000-4000-8000-00000000c701',
  'recepcion', '00000000-0000-4000-8000-00000000b701', true);

insert into public.qb_merchandise_receipts (id, receipt_date, status, created_by)
values ('00000000-0000-4000-8000-00000000e701', current_date, 'borrador', '00000000-0000-4000-8000-00000000a701');
insert into public.qb_merchandise_receipt_lines
  (id, receipt_id, product_id, allowed_unit_id, source_kind, source_unit_id, source_label,
   source_quantity, base_unit_id, base_unit_symbol, base_quantity, conversion_factor_to_base,
   unit_cost, total_cost, requires_classification, reference_unit_id, reference_price,
   reference_price_origin, is_warehouse_purchase, created_by)
values ('00000000-0000-4000-8000-00000000f701', '00000000-0000-4000-8000-00000000e701',
  '00000000-0000-4000-8000-00000000c701', '00000000-0000-4000-8000-00000000b711',
  'universal_unit', '00000000-0000-4000-8000-00000000b701', 'KG', 5,
  '00000000-0000-4000-8000-00000000b701', 'KG', 5, 1, 14, 70, false,
  '00000000-0000-4000-8000-00000000b702', 140, 'manual', true,
  '00000000-0000-4000-8000-00000000a701');
insert into public.qb_conversion_snapshots
  (id, source_table, source_id, product_id, dimension_code, source_kind, source_unit_id,
   source_label, source_quantity, base_unit_id, base_unit_symbol, base_quantity,
   conversion_factor_to_base, snapshot, created_by)
values ('00000000-0000-4000-8000-00000000a711', 'qb_merchandise_receipt_lines',
  '00000000-0000-4000-8000-00000000f701', '00000000-0000-4000-8000-00000000c701',
  'qa_rect_weight', 'universal_unit', '00000000-0000-4000-8000-00000000b701',
  'KG', 5, '00000000-0000-4000-8000-00000000b701', 'KG', 5, 1, '{}',
  '00000000-0000-4000-8000-00000000a701');
update public.qb_merchandise_receipt_lines set conversion_snapshot_id='00000000-0000-4000-8000-00000000a711'
 where id='00000000-0000-4000-8000-00000000f701';

select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-00000000a701', true);
select public.set_warehouse_purchase_actual_quantity('00000000-0000-4000-8000-00000000f701', 5);
select public.confirm_qb_warehouse_purchase_draft('00000000-0000-4000-8000-00000000e701');

do $$
declare
  v_updated_at timestamptz;
  v_result jsonb;
  v_replay jsonb;
  v_key uuid := '00000000-0000-4000-8000-00000000a799';
  v_lot_id uuid;
  v_current_updated_at timestamptz;
  v_source_receipt_movement_id uuid;
begin
  select updated_at into v_updated_at from public.qb_merchandise_receipt_lines
   where id='00000000-0000-4000-8000-00000000f701';
  v_result := public.rectify_qb_confirmed_warehouse_purchase(
    '00000000-0000-4000-8000-00000000f701', v_updated_at,
    '00000000-0000-4000-8000-00000000c701', 6, 12.5,
    '00000000-0000-4000-8000-00000000b711', null,
    '00000000-0000-4000-8000-00000000b702', 125, 'manual',
    'Rectificación QA aprobada', 6, '00000000-0000-4000-8000-00000000b701',
    'Corrección del peso y costo según factura ficticia QA.', v_key);

  if coalesce((v_result->>'replayed')::boolean, true) then raise exception 'First rectification unexpectedly replayed'; end if;
  if (select stock_current from public.products where id='00000000-0000-4000-8000-00000000c701') <> 6 then
    raise exception 'Stock should be 6 after replacing the unconsumed 5 KG receipt lot.';
  end if;
  if (select total_cost from public.qb_merchandise_receipt_lines where id='00000000-0000-4000-8000-00000000f701') <> 75
    or (select base_quantity from public.qb_merchandise_receipt_lines where id='00000000-0000-4000-8000-00000000f701') <> 6 then
    raise exception 'Confirmed line was not rectified to 6 KG at Bs 12.50 (total Bs 75).';
  end if;
  if (select count(*) from public.inventory_movements where purchase_rectification_id=(v_result->>'rectification_id')::uuid) <> 2
    or (select count(*) from public.qb_merchandise_receipt_movements where purchase_rectification_id=(v_result->>'rectification_id')::uuid) <> 1
    or (select count(*) from public.inventory_lot_writeoffs where purchase_rectification_id=(v_result->>'rectification_id')::uuid) <> 1 then
    raise exception 'Rectification did not record paired stock compensation, replacement entry and old lot writeoff.';
  end if;
  if not exists (select 1 from public.inventory_lots lot
      join public.qb_merchandise_receipt_movements source on source.id=lot.source_receipt_movement_id
      where source.purchase_rectification_id=(v_result->>'rectification_id')::uuid
        and lot.initial_quantity=6 and lot.remaining_quantity=6 and lot.unit_cost=12.5) then
    raise exception 'Corrected FIFO lot was not created at corrected quantity/cost.';
  end if;
  v_replay := public.rectify_qb_confirmed_warehouse_purchase(
    '00000000-0000-4000-8000-00000000f701', v_updated_at,
    '00000000-0000-4000-8000-00000000c701', 6, 12.5,
    '00000000-0000-4000-8000-00000000b711', null,
    '00000000-0000-4000-8000-00000000b702', 125, 'manual',
    'Rectificación QA aprobada', 6, '00000000-0000-4000-8000-00000000b701',
    'Corrección del peso y costo según factura ficticia QA.', v_key);
  if not coalesce((v_replay->>'replayed')::boolean, false) then raise exception 'Idempotent retry did not return the original event'; end if;
  if (select count(*) from public.inventory_movements where purchase_rectification_id=(v_result->>'rectification_id')::uuid) <> 2 then
    raise exception 'Idempotent retry duplicated stock movements';
  end if;
  select id into v_source_receipt_movement_id from public.qb_merchandise_receipt_movements
   where inventory_movement_id=(v_result->>'replacement_movement_id')::uuid;
  select updated_at into v_current_updated_at from public.qb_merchandise_receipt_lines
   where id='00000000-0000-4000-8000-00000000f701';

  -- A stale client version must not overwrite the already-rectified line.
  begin
    perform public.rectify_qb_confirmed_warehouse_purchase(
      '00000000-0000-4000-8000-00000000f701', v_current_updated_at - interval '1 second',
      '00000000-0000-4000-8000-00000000c701', 6, 12.5,
      '00000000-0000-4000-8000-00000000b711', null,
      '00000000-0000-4000-8000-00000000b702', 125, 'manual',
      'Rectificación QA aprobada', 6, '00000000-0000-4000-8000-00000000b701',
      'Versión obsoleta de la rectificación QA.', '00000000-0000-4000-8000-00000000a798');
    raise exception 'Stale purchase version was accepted';
  exception when others then
    if sqlerrm = 'Stale purchase version was accepted' then raise; end if;
    if sqlerrm not like '%QB_PURCHASE_RECTIFICATION_CONFLICT%' then raise; end if;
  end;

  -- Reusing the same key with a different payload is rejected.
  begin
    perform public.rectify_qb_confirmed_warehouse_purchase(
      '00000000-0000-4000-8000-00000000f701', v_updated_at,
      '00000000-0000-4000-8000-00000000c701', 7, 12.5,
      '00000000-0000-4000-8000-00000000b711', null,
      '00000000-0000-4000-8000-00000000b702', 125, 'manual',
      'Rectificación QA aprobada', 7, '00000000-0000-4000-8000-00000000b701',
      'Corrección del peso y costo según factura ficticia QA.', v_key);
    raise exception 'Changed payload reused an idempotency key';
  exception when others then
    if sqlerrm = 'Changed payload reused an idempotency key' then raise; end if;
    if sqlerrm not like '%QB_PURCHASE_RECTIFICATION_IDEMPOTENCY_CONFLICT%' then raise; end if;
  end;

  -- A completed reconciliation using this purchase is a downstream dependency.
  insert into public.customer_accounts(id,email,full_name,business_name,responsible_name)
  values ('00000000-0000-4000-8000-00000000c721','purchase-rectification@example.invalid',
    'Cliente ficticio de rectificación','Negocio QA','QA');
  insert into public.qb_customer_locations(id,customer_account_id,address)
  values ('00000000-0000-4000-8000-00000000c722','00000000-0000-4000-8000-00000000c721','Dirección QA');
  insert into public.qb_orders(id, public_reference, customer_account_id, customer_location_id, status, idempotency_key)
  values ('00000000-0000-4000-8000-00000000e721', 'QB-RECT-QA-ORDER',
    '00000000-0000-4000-8000-00000000c721','00000000-0000-4000-8000-00000000c722','entregado_pendiente_recibo',
    '00000000-0000-4000-8000-00000000e721');
  insert into public.qb_order_items
    (id, order_id, product_id, allowed_unit_id, source_kind, source_unit_id, source_label,
     requested_quantity, base_unit_id, base_unit_symbol, base_quantity, conversion_factor_to_base)
  values ('00000000-0000-4000-8000-00000000f721', '00000000-0000-4000-8000-00000000e721',
    '00000000-0000-4000-8000-00000000c701', '00000000-0000-4000-8000-00000000b711',
    'universal_unit', '00000000-0000-4000-8000-00000000b701', 'KG', 1,
    '00000000-0000-4000-8000-00000000b701', 'KG', 1, 1);
  insert into public.qb_order_preparations(id, order_id, status)
  values ('00000000-0000-4000-8000-00000000e722', '00000000-0000-4000-8000-00000000e721', 'preparado');
  insert into public.qb_order_preparation_items
    (id, preparation_id, order_item_id, product_id, requested_source_label, requested_quantity,
     requested_base_unit_id, requested_base_unit_symbol, requested_base_quantity,
     actual_allowed_unit_id, actual_source_kind, actual_source_unit_id, actual_source_label,
     actual_quantity, actual_base_unit_id, actual_base_unit_symbol, actual_base_quantity,
     conversion_factor_to_base, status)
  values ('00000000-0000-4000-8000-00000000f722', '00000000-0000-4000-8000-00000000e722',
    '00000000-0000-4000-8000-00000000f721', '00000000-0000-4000-8000-00000000c701',
    'KG', 1, '00000000-0000-4000-8000-00000000b701', 'KG', 1,
    '00000000-0000-4000-8000-00000000b711', 'universal_unit', '00000000-0000-4000-8000-00000000b701', 'KG',
    1, '00000000-0000-4000-8000-00000000b701', 'KG', 1, 1, 'completo');
  insert into public.qb_order_delivery_items
    (id, order_id, order_item_id, preparation_item_id, product_id, source_label,
     base_unit_id, base_unit_symbol, conversion_factor_to_base, prepared_quantity_snapshot,
     prepared_base_quantity_snapshot, delivered_quantity, delivered_base_quantity, delivery_check)
  values ('00000000-0000-4000-8000-00000000f723', '00000000-0000-4000-8000-00000000e721',
    '00000000-0000-4000-8000-00000000f721', '00000000-0000-4000-8000-00000000f722',
    '00000000-0000-4000-8000-00000000c701', 'KG', '00000000-0000-4000-8000-00000000b701', 'KG', 1, 1, 1, 1, 1, true);
  insert into public.qb_order_delivery_movements
    (id, order_id, preparation_id, preparation_item_id, product_id, delivered_base_quantity,
     delivery_item_id, warehouse_base_quantity)
  values ('00000000-0000-4000-8000-00000000e723', '00000000-0000-4000-8000-00000000e721',
    '00000000-0000-4000-8000-00000000e722', '00000000-0000-4000-8000-00000000f722',
    '00000000-0000-4000-8000-00000000c701', 1, '00000000-0000-4000-8000-00000000f723', 0);
  insert into public.qb_same_day_reconciliation_requests
    (id, delivery_movement_id, delivery_item_id, order_id, product_id, operational_date,
     delivered_base_quantity, warehouse_base_quantity, externally_sourced_base_quantity,
     pending_quantity, reconciled_quantity, classification, status, idempotency_key, classified_by)
  values ('00000000-0000-4000-8000-00000000e724', '00000000-0000-4000-8000-00000000e723',
    '00000000-0000-4000-8000-00000000f723', '00000000-0000-4000-8000-00000000e721',
    '00000000-0000-4000-8000-00000000c701', current_date, 1, 0, 1, 1, 1,
    'pending', 'reconciled', '00000000-0000-4000-8000-00000000e724', '00000000-0000-4000-8000-00000000a701');
  insert into public.qb_same_day_reconciliation_allocations
    (id, request_id, source_receipt_movement_id, inventory_movement_id, quantity, allocated_by)
  values ('00000000-0000-4000-8000-00000000f724', '00000000-0000-4000-8000-00000000e724',
    v_source_receipt_movement_id, (v_result->>'replacement_movement_id')::uuid, 1,
    '00000000-0000-4000-8000-00000000a701');
  select updated_at into v_current_updated_at from public.qb_merchandise_receipt_lines
   where id='00000000-0000-4000-8000-00000000f701';
  begin
    perform public.rectify_qb_confirmed_warehouse_purchase(
      '00000000-0000-4000-8000-00000000f701', v_current_updated_at,
      '00000000-0000-4000-8000-00000000c701', 6, 12.5,
      '00000000-0000-4000-8000-00000000b711', null,
      '00000000-0000-4000-8000-00000000b702', 125, 'manual',
      'Rectificación QA aprobada', 6, '00000000-0000-4000-8000-00000000b701',
      'Compra QA concilió entrega ficticia.', '00000000-0000-4000-8000-00000000a794');
    raise exception 'Reconciled purchase was allowed';
  exception when others then
    if sqlerrm = 'Reconciled purchase was allowed' then raise; end if;
    if sqlerrm not like '%QB_PURCHASE_RECONCILIATION_DEPENDENCY%' then raise; end if;
  end;

  -- Reconciliation artifacts are rolled back only as part of this test transaction.
  delete from public.qb_same_day_reconciliation_allocations where id='00000000-0000-4000-8000-00000000f724';
  delete from public.qb_same_day_reconciliation_requests where id='00000000-0000-4000-8000-00000000e724';

  insert into public.qb_receipts(id,receipt_number,customer_account_id,status,issued_at)
  values ('00000000-0000-4000-8000-00000000e725','QA-RECT-ISSUED-001',
    '00000000-0000-4000-8000-00000000c721','emitido',now());
  insert into public.qb_receipt_orders(id,receipt_id,order_id,customer_account_id,inclusion_status)
  values ('00000000-0000-4000-8000-00000000e726','00000000-0000-4000-8000-00000000e725',
    '00000000-0000-4000-8000-00000000e721','00000000-0000-4000-8000-00000000c721','emitido');
  insert into public.qb_receipt_lines
    (id,receipt_id,receipt_order_id,order_id,preparation_item_id,product_id,
     product_name_snapshot,delivered_base_quantity,base_unit_id,base_unit_symbol,
     visible_unit_label,warehouse_purchase_line_id)
  values ('00000000-0000-4000-8000-00000000f727','00000000-0000-4000-8000-00000000e725',
    '00000000-0000-4000-8000-00000000e726','00000000-0000-4000-8000-00000000e721',
    '00000000-0000-4000-8000-00000000f722','00000000-0000-4000-8000-00000000c701',
    'Producto QA rectificación',1,'00000000-0000-4000-8000-00000000b701','KG','1 KG',
    '00000000-0000-4000-8000-00000000f701');
  begin
    perform public.rectify_qb_confirmed_warehouse_purchase(
      '00000000-0000-4000-8000-00000000f701', v_current_updated_at,
      '00000000-0000-4000-8000-00000000c701', 6, 12.5,
      '00000000-0000-4000-8000-00000000b711', null,
      '00000000-0000-4000-8000-00000000b702', 125, 'manual',
      'Rectificación QA aprobada', 6, '00000000-0000-4000-8000-00000000b701',
      'Compra QA enlazada a recibo emitido.', '00000000-0000-4000-8000-00000000a793');
    raise exception 'Purchase linked to an issued receipt was allowed';
  exception when others then
    if sqlerrm = 'Purchase linked to an issued receipt was allowed' then raise; end if;
    if sqlerrm not like '%QB_PURCHASE_ISSUED_RECEIPT_DEPENDENCY%' then raise; end if;
  end;
  update public.qb_receipts set status='borrador' where id='00000000-0000-4000-8000-00000000e725';
  begin
    perform public.rectify_qb_confirmed_warehouse_purchase(
      '00000000-0000-4000-8000-00000000f701', v_current_updated_at,
      '00000000-0000-4000-8000-00000000c701', 6, 12.5,
      '00000000-0000-4000-8000-00000000b711', null,
      '00000000-0000-4000-8000-00000000b702', 125, 'manual',
      'Rectificación QA aprobada', 6, '00000000-0000-4000-8000-00000000b701',
      'Compra QA enlazada a borrador de recibo.', '00000000-0000-4000-8000-00000000a792');
    raise exception 'Purchase linked to a draft receipt was allowed';
  exception when others then
    if sqlerrm = 'Purchase linked to a draft receipt was allowed' then raise; end if;
    if sqlerrm not like '%QB_PURCHASE_RECEIPT_DRAFT_DEPENDENCY%' then raise; end if;
  end;

  -- Partial and full FIFO consumption are represented by matching consumption ledger entries.
  select lot.id into v_lot_id from public.inventory_lots lot
    join public.qb_merchandise_receipt_movements source on source.id=lot.source_receipt_movement_id
   where source.inventory_movement_id=(v_result->>'replacement_movement_id')::uuid;
  insert into public.inventory_movements
    (id, product_id, movement_type, quantity, stock_before, stock_after, reason, created_by)
  values ('00000000-0000-4000-8000-00000000f725', '00000000-0000-4000-8000-00000000c701',
    'salida', 1, 6, 5, 'Salida FIFO ficticia para contrato de rectificación', '00000000-0000-4000-8000-00000000a701');
  update public.qb_order_delivery_movements set inventory_movement_id='00000000-0000-4000-8000-00000000f725',
    warehouse_base_quantity=1 where id='00000000-0000-4000-8000-00000000e723';
  update public.qb_order_delivery_items set warehouse_used_base_quantity=1,
    pending_incoming_base_quantity=0 where id='00000000-0000-4000-8000-00000000f723';
  insert into public.inventory_lot_consumptions
    (id, lot_id, product_id, delivery_movement_id, inventory_movement_id,
     quantity_consumed, unit_cost, total_cost, cost_status)
  values ('00000000-0000-4000-8000-00000000f726', v_lot_id,
    '00000000-0000-4000-8000-00000000c701', '00000000-0000-4000-8000-00000000e723',
    '00000000-0000-4000-8000-00000000f725', 1, 12.5, 12.5, 'known');
  select updated_at into v_current_updated_at from public.qb_merchandise_receipt_lines
   where id='00000000-0000-4000-8000-00000000f701';
  update public.inventory_lots set remaining_quantity=5 where id=v_lot_id;
  begin
    perform public.rectify_qb_confirmed_warehouse_purchase(
      '00000000-0000-4000-8000-00000000f701', v_current_updated_at,
      '00000000-0000-4000-8000-00000000c701', 6, 12.5,
      '00000000-0000-4000-8000-00000000b711', null,
      '00000000-0000-4000-8000-00000000b702', 125, 'manual',
      'Rectificación QA aprobada', 6, '00000000-0000-4000-8000-00000000b701',
      'Compra QA parcialmente consumida.', '00000000-0000-4000-8000-00000000a796');
    raise exception 'Partially consumed lot was allowed';
  exception when others then
    if sqlerrm = 'Partially consumed lot was allowed' then raise; end if;
    if sqlerrm not like '%QB_PURCHASE_FIFO_DEPENDENCY%' then raise; end if;
  end;
  update public.inventory_lot_consumptions set quantity_consumed=6, total_cost=75
   where id='00000000-0000-4000-8000-00000000f726';
  update public.inventory_lots set remaining_quantity=0 where id=v_lot_id;
  begin
    perform public.rectify_qb_confirmed_warehouse_purchase(
      '00000000-0000-4000-8000-00000000f701', v_current_updated_at,
      '00000000-0000-4000-8000-00000000c701', 6, 12.5,
      '00000000-0000-4000-8000-00000000b711', null,
      '00000000-0000-4000-8000-00000000b702', 125, 'manual',
      'Rectificación QA aprobada', 6, '00000000-0000-4000-8000-00000000b701',
      'Compra QA totalmente consumida.', '00000000-0000-4000-8000-00000000a795');
    raise exception 'Fully consumed lot was allowed';
  exception when others then
    if sqlerrm = 'Fully consumed lot was allowed' then raise; end if;
    if sqlerrm not like '%QB_PURCHASE_FIFO_DEPENDENCY%' then raise; end if;
  end;
  update public.inventory_lots set remaining_quantity=6 where id=v_lot_id;

  -- The immutable audit cannot be edited and the confirmed source cannot be changed directly.
  begin
    update public.qb_merchandise_receipt_lines set notes='direct edit'
     where id='00000000-0000-4000-8000-00000000f701';
    raise exception 'Confirmed purchase direct edit was allowed';
  exception when others then
    if sqlerrm = 'Confirmed purchase direct edit was allowed' then raise; end if;
    if sqlerrm not like '%QB_PURCHASE_CONFIRMED_LINE_EDIT_BLOCKED%' then raise; end if;
  end;
  begin
    update public.qb_warehouse_purchase_rectifications set reason='edited audit'
     where id=(v_result->>'rectification_id')::uuid;
    raise exception 'Rectification audit update was allowed';
  exception when others then
    if sqlerrm = 'Rectification audit update was allowed' then raise; end if;
    if sqlerrm not like '%QB_PURCHASE_RECTIFICATION_AUDIT_IMMUTABLE%' then raise; end if;
  end;
end $$;

-- A non-administrator cannot execute the administrative RPC.
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-00000000a702', true);
do $$ begin
  perform public.rectify_qb_confirmed_warehouse_purchase(
    '00000000-0000-4000-8000-00000000f701', now(),
    '00000000-0000-4000-8000-00000000c701', 6, 12.5,
    '00000000-0000-4000-8000-00000000b711', null,
    '00000000-0000-4000-8000-00000000b702', 125, 'manual',
    'Intento no autorizado', 6, '00000000-0000-4000-8000-00000000b701',
    'Intento de rectificación sin rol administrador.', '00000000-0000-4000-8000-00000000a798');
  raise exception 'Non-administrator rectification unexpectedly succeeded';
exception when others then
  if sqlerrm = 'Non-administrator rectification unexpectedly succeeded' then raise; end if;
  if sqlerrm not like '%Solo un administrador activo%' then raise; end if;
end $$;

rollback;
