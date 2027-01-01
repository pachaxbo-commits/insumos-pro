-- SQL rollback verification contract for meeting corrections (2026-12-31 / PR #38).
-- Covers:
--   1. Physical unit conversion & consolidation (LIBRA, ARROBA, CUARTILLA, KG, UNIDAD)
--      with non-zero original balances and kg physical lots.
--   2. Real Mica cases:
--      - Papa Holandesa Mediana (202.5 KG / Bs 1,800; purchase after draft receipt same day)
--      - Pimentón Rojo (1 CAJA = 11.25 KG = Bs 200; and acceptance 20 KG = Bs 100)
--      - Pimentón Verde (historical FIFO lot 26/11/2026 conserved, date shown in summary)
--      - Naranja (200 in - 50 out = 150, merma 20 = 130, idempotency, reset to 0, Kardex)
--      - Zanahoria (LIBRA line with no cost stays pending)
--   3. FIFO/manual/issued protections & unknown historical lot guard
--   4. Permissions (Supervisor blocked from stock adjustments with 42501)
-- Always ends with ROLLBACK. NEVER run in Production.

begin;

do $$
declare
  v_admin uuid := gen_random_uuid();
  v_supervisor uuid := gen_random_uuid();
  v_customer uuid := gen_random_uuid();
  v_location uuid := gen_random_uuid();
  v_kg_canon uuid;
  v_unit_canon uuid;
  v_arroba_canon uuid;
  v_libra_canon uuid;
  v_cuartilla_canon uuid;
  v_legacy_kg uuid;
  v_legacy_unit uuid;
  v_legacy_libra uuid;
  v_legacy_arroba uuid;
  v_legacy_cuartilla uuid;
  v_prod_libra uuid := gen_random_uuid();
  v_prod_arroba uuid := gen_random_uuid();
  v_prod_cuartilla uuid := gen_random_uuid();
  v_prod_papa uuid := gen_random_uuid();
  v_prod_pimenton uuid := gen_random_uuid();
  v_prod_pimenton_verde uuid := gen_random_uuid();
  v_prod_naranja uuid := gen_random_uuid();
  v_prod_zanahoria uuid := gen_random_uuid();
  v_prod_unknown_fifo uuid := gen_random_uuid();
  v_ord_papa uuid;
  v_ord_papa_manual uuid;
  v_ord_papa_issued uuid;
  v_ord_pv uuid;
  v_ord_zan uuid;
  v_ord_unk uuid;
  v_item_id uuid;
  v_prep_id uuid;
  v_deliv_id uuid;
  v_mv_id uuid;
  v_rcpt_papa uuid;
  v_rcpt_manual uuid;
  v_rcpt_issued uuid;
  v_rcpt_pv uuid;
  v_rcpt_zan uuid;
  v_rcpt_unk uuid;
  v_purch_papa uuid;
  v_purch_pimenton uuid;
  v_purch_pimenton_20 uuid;
  v_purch_pv uuid;
  v_purch_libra uuid;
  v_purch_unk uuid;
  v_rm_id uuid;
  v_lot_id uuid;
  v_line_id uuid;
  v_line_manual uuid;
  v_line_issued uuid;
  v_allowed_kg uuid;
  v_allowed_unit uuid;
  v_allowed_libra uuid;
  v_allowed_arroba uuid;
  v_stamp timestamptz;
  v_key1 uuid := gen_random_uuid();
  v_key2 uuid := gen_random_uuid();
  v_key3 uuid := gen_random_uuid();
  v_key_reset uuid := gen_random_uuid();
  v_bal_count integer;
  v_bal_qty numeric;
  v_failed boolean := false;
  v_ref record;
  v_kardex jsonb;
  v_fifo_ctx record;
  v_today date := (now() at time zone 'America/La_Paz')::date;
  v_cuartilla_factor numeric;
  v_updated_lines integer;
begin
  -- Test identities (rollback removes everything)
  insert into auth.users(id, email) values
    (v_admin, 'qa-admin-pr38-' || v_admin || '@qa.invalid'),
    (v_supervisor, 'qa-sup-pr38-' || v_supervisor || '@qa.invalid'),
    (v_customer, 'qa-cust-pr38-' || v_customer || '@qa.invalid');
  insert into public.profiles(id, full_name, role, is_active) values
    (v_admin, 'Admin QA PR38', 'administrador', true),
    (v_supervisor, 'Supervisor QA PR38', 'supervisor', true);
  insert into public.customer_accounts(id, email, full_name, business_name, responsible_name)
    values (v_customer, 'qa-cust-pr38-' || v_customer || '@qa.invalid', 'Cliente QA PR38', 'Cliente QA PR38', 'QA');
  insert into public.qb_customer_locations(id, customer_account_id, address)
    values (v_location, v_customer, 'Dirección sintética QA PR38');

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);

  -- Resolve canonical & legacy units
  select u.id into strict v_kg_canon from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'peso' and u.code = 'kg' limit 1;
  select u.id into strict v_unit_canon from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'unidad' and u.code = 'unidad' limit 1;
  select u.id into strict v_arroba_canon from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'peso' and u.code = 'arroba' limit 1;
  select u.id into strict v_libra_canon from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'peso' and u.code = 'libra' limit 1;
  select u.id, u.conversion_factor_to_base into strict v_cuartilla_canon, v_cuartilla_factor
    from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'peso' and u.code = 'cuartilla' limit 1;
  assert v_cuartilla_factor = 2.7, 'CUARTILLA factor must stay 2.7, got ' || v_cuartilla_factor;

  select u.id into v_legacy_kg from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'legacy_dump' and upper(trim(u.symbol)) = 'KG' limit 1;
  select u.id into v_legacy_unit from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'legacy_dump' and upper(trim(u.symbol)) = 'UNIDAD' limit 1;
  select u.id into v_legacy_libra from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'legacy_dump' and upper(trim(u.symbol)) = 'LIBRA' limit 1;
  select u.id into v_legacy_arroba from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'legacy_dump' and upper(trim(u.symbol)) = 'ARROBA' limit 1;
  select u.id into v_legacy_cuartilla from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'legacy_dump' and upper(trim(u.symbol)) = 'CUARTILLA' limit 1;

  v_legacy_kg := coalesce(v_legacy_kg, v_kg_canon);
  v_legacy_unit := coalesce(v_legacy_unit, v_unit_canon);
  v_legacy_libra := coalesce(v_legacy_libra, v_libra_canon);
  v_legacy_arroba := coalesce(v_legacy_arroba, v_arroba_canon);
  v_legacy_cuartilla := coalesce(v_legacy_cuartilla, v_cuartilla_canon);

  -- ==========================================================================
  -- SECTION A: Canonical mapping & exact factor conversions
  -- ==========================================================================
  assert private.qb_canonical_physical_unit_id(v_legacy_kg) = v_kg_canon, 'legacy KG must map to kg';
  assert private.qb_canonical_physical_unit_id(v_legacy_libra) = v_kg_canon, 'legacy LIBRA must map to peso/kg';
  assert private.qb_canonical_physical_unit_id(v_legacy_arroba) = v_kg_canon, 'legacy ARROBA must map to peso/kg';
  assert private.qb_canonical_physical_unit_id(v_legacy_cuartilla) = v_kg_canon, 'legacy CUARTILLA must map to peso/kg';
  assert private.qb_canonical_physical_unit_id(v_legacy_unit) = v_unit_canon, 'legacy UNIDAD must map to unidad';
  assert private.qb_physical_qty_factor(v_kg_canon, v_legacy_unit) is null, 'KG and UNIDAD must never convert';
  assert round(private.qb_physical_qty_factor(v_legacy_arroba, v_kg_canon), 6) = 11.25, '1 ARROBA must equal 11.25 KG';
  assert round(private.qb_physical_qty_factor(v_legacy_cuartilla, v_kg_canon), 6) = 2.7, '1 CUARTILLA must equal 2.7 KG';
  assert round(private.qb_physical_qty_factor(v_legacy_libra, v_kg_canon), 6) = 0.453592, '1 LIBRA must equal 0.453592 KG';

  -- Helper: insert synthetic kg lot on original-unit product (simulates pre-PR38 kg lot)
  -- A1: LIBRA original stock 10 + pre-existing 4.53592 KG lot (@ Bs 10/KG) = 20 LIBRA
  insert into public.products(id, name, stock_current, stock_minimum, purchase_price, sale_price, is_active, is_sellable)
    values (v_prod_libra, 'QA LIBRA CONSOLIDACION PR38', 10, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, is_qb_active)
    values (v_prod_libra, v_legacy_libra, v_legacy_libra, v_legacy_libra, true);
  v_purch_libra := public.save_qb_physical_warehouse_purchase(
    null, null,
    jsonb_build_object('product_id', v_prod_libra, 'date', v_today, 'label', 'KG', 'quantity', 1, 'unit_cost', 45.3592, 'notes', 'QA LIBRA <- KG'),
    4.53592, v_kg_canon
  );
  perform public.confirm_qb_warehouse_purchase_draft(v_purch_libra);

  select count(*), max(quantity) into v_bal_count, v_bal_qty
    from public.get_qb_physical_inventory_balances(array[v_prod_libra]);
  assert v_bal_count = 1, 'LIBRA product must have 1 consolidated balance row, got ' || v_bal_count;
  assert abs(v_bal_qty - 20) < 0.001, '10 LIBRA + 4.53592 KG must equal 20 LIBRA, got ' || v_bal_qty;

  -- Check same-day cost reference converts Bs 10/KG -> Bs 4.53592/LIBRA
  select * into v_ref from private.resolve_same_day_purchase_reference_cost(
    v_prod_libra, v_legacy_libra, 10, null, v_today, v_today
  );
  assert v_ref.purchase_line_id is not null and abs(v_ref.cost_base_unit - 4.53592) < 0.0001,
    'LIBRA ref cost must be ~4.53592 Bs/LIBRA, got ' || coalesce(v_ref.cost_base_unit::text, 'NULL');

  -- Also test pre-existing physical_inventory_unit_id = kg lot on LIBRA product
  insert into public.inventory_movements(id, product_id, movement_type, quantity, stock_before, stock_after, reason, created_by, physical_inventory_unit_id)
    values (gen_random_uuid(), v_prod_libra, 'entrada', 4.53592, 0, 4.53592, 'QA legacy kg lot', v_admin, v_kg_canon)
    returning id into v_mv_id;
  insert into public.inventory_lots(product_id, initial_quantity, remaining_quantity, unit_cost, received_at, physical_inventory_unit_id, source_inventory_adjustment_id)
    values (v_prod_libra, 4.53592, 4.53592, 10, clock_timestamp(), v_kg_canon, v_mv_id);

  select count(*), max(quantity) into v_bal_count, v_bal_qty
    from public.get_qb_physical_inventory_balances(array[v_prod_libra]);
  assert v_bal_count = 1, 'LIBRA product with kg physical lot must still be 1 consolidated row';
  assert abs(v_bal_qty - 30) < 0.001, '20 LIBRA + 4.53592 KG lot must equal 30 LIBRA, got ' || v_bal_qty;

  -- Merma 5 LIBRA -> 25 LIBRA, then reset to 0 must drain both original and kg lot with NO dust
  perform public.register_qb_stock_adjustment(v_prod_libra, null, 'merma', 5, 30, null, 'Merma QA LIBRA', null, gen_random_uuid());
  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_libra]) where basis = 'original';
  assert abs(v_bal_qty - 25) < 0.001, 'After merma 5 LIBRA, expected 25, got ' || v_bal_qty;

  perform public.register_qb_stock_adjustment(v_prod_libra, null, 'ajuste', 0, 25, null, 'Reset cero LIBRA QA', null, gen_random_uuid());
  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_libra]) where basis = 'original';
  assert v_bal_qty = 0, 'Reset to zero on LIBRA + kg lot must leave exactly 0, got ' || v_bal_qty;
  assert (select coalesce(sum(remaining_quantity), 0) from public.inventory_lots where product_id = v_prod_libra) = 0,
    'No lot dust may remain after reset to zero on LIBRA';

  -- A2: ARROBA original stock 2 + pre-existing 11.25 KG lot (@ Bs 8/KG) = 3 ARROBA
  insert into public.products(id, name, stock_current, stock_minimum, purchase_price, sale_price, is_active, is_sellable)
    values (v_prod_arroba, 'QA ARROBA CONSOLIDACION PR38', 2, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, is_qb_active)
    values (v_prod_arroba, v_legacy_arroba, v_legacy_arroba, v_legacy_arroba, true);
  insert into public.inventory_movements(id, product_id, movement_type, quantity, stock_before, stock_after, reason, created_by, physical_inventory_unit_id)
    values (gen_random_uuid(), v_prod_arroba, 'entrada', 11.25, 0, 11.25, 'QA kg lot on ARROBA', v_admin, v_kg_canon)
    returning id into v_mv_id;
  insert into public.inventory_lots(product_id, initial_quantity, remaining_quantity, unit_cost, received_at, physical_inventory_unit_id, source_inventory_adjustment_id)
    values (v_prod_arroba, 11.25, 11.25, 8, clock_timestamp(), v_kg_canon, v_mv_id);

  select count(*), max(quantity) into v_bal_count, v_bal_qty
    from public.get_qb_physical_inventory_balances(array[v_prod_arroba]);
  assert v_bal_count = 1 and abs(v_bal_qty - 3) < 0.0001,
    '2 ARROBA + 11.25 KG must equal 3 ARROBA, got count=' || v_bal_count || ' qty=' || v_bal_qty;

  -- Purchase 11.25 KG = Bs 90 (Bs 8/KG) -> ref cost for ARROBA must be Bs 90/ARROBA
  v_mv_id := public.save_qb_physical_warehouse_purchase(
    null, null,
    jsonb_build_object('product_id', v_prod_arroba, 'date', v_today, 'label', 'ARROBA', 'quantity', 1, 'unit_cost', 90, 'notes', 'QA ARROBA'),
    11.25, v_kg_canon
  );
  perform public.confirm_qb_warehouse_purchase_draft(v_mv_id);
  select * into v_ref from private.resolve_same_day_purchase_reference_cost(
    v_prod_arroba, v_legacy_arroba, 1, null, v_today, v_today
  );
  assert v_ref.purchase_line_id is not null and abs(v_ref.cost_base_unit - 90) < 0.0001,
    'ARROBA ref cost must be Bs 90/ARROBA, got ' || coalesce(v_ref.cost_base_unit::text, 'NULL');

  -- A3: CUARTILLA original stock 3 + pre-existing 2.7 KG lot (@ Bs 10/KG) = 4 CUARTILLA (factor 2.7 intact)
  insert into public.products(id, name, stock_current, stock_minimum, purchase_price, sale_price, is_active, is_sellable)
    values (v_prod_cuartilla, 'QA CUARTILLA CONSOLIDACION PR38', 3, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, is_qb_active)
    values (v_prod_cuartilla, v_legacy_cuartilla, v_legacy_cuartilla, v_legacy_cuartilla, true);
  insert into public.inventory_movements(id, product_id, movement_type, quantity, stock_before, stock_after, reason, created_by, physical_inventory_unit_id)
    values (gen_random_uuid(), v_prod_cuartilla, 'entrada', 2.7, 0, 2.7, 'QA kg lot on CUARTILLA', v_admin, v_kg_canon)
    returning id into v_mv_id;
  insert into public.inventory_lots(product_id, initial_quantity, remaining_quantity, unit_cost, received_at, physical_inventory_unit_id, source_inventory_adjustment_id)
    values (v_prod_cuartilla, 2.7, 2.7, 10, clock_timestamp(), v_kg_canon, v_mv_id);

  select count(*), max(quantity) into v_bal_count, v_bal_qty
    from public.get_qb_physical_inventory_balances(array[v_prod_cuartilla]);
  assert v_bal_count = 1 and abs(v_bal_qty - 4) < 0.0001,
    '3 CUARTILLA + 2.7 KG must equal 4 CUARTILLA, got count=' || v_bal_count || ' qty=' || v_bal_qty;

  v_mv_id := public.save_qb_physical_warehouse_purchase(
    null, null,
    jsonb_build_object('product_id', v_prod_cuartilla, 'date', v_today, 'label', 'CUARTILLA', 'quantity', 1, 'unit_cost', 27, 'notes', 'QA CUARTILLA'),
    2.7, v_kg_canon
  );
  perform public.confirm_qb_warehouse_purchase_draft(v_mv_id);
  select * into v_ref from private.resolve_same_day_purchase_reference_cost(
    v_prod_cuartilla, v_legacy_cuartilla, 1, null, v_today, v_today
  );
  assert v_ref.purchase_line_id is not null and abs(v_ref.cost_base_unit - 27) < 0.0001,
    'CUARTILLA ref cost must be Bs 27/CUARTILLA, got ' || coalesce(v_ref.cost_base_unit::text, 'NULL');
  assert (select conversion_factor_to_base from public.qb_units where id = v_cuartilla_canon) = 2.7,
    'CUARTILLA configured factor must stay 2.7';

  -- ==========================================================================
  -- SECTION B: Real Mica Cases
  -- ==========================================================================

  -- B1: Papa Holandesa Mediana (legacy_1 KG, stock 0)
  -- Create order + external delivery (22.5 KG) + draft receipt BEFORE same-day purchase!
  insert into public.products(id, name, stock_current, stock_minimum, purchase_price, sale_price, is_active, is_sellable)
    values (v_prod_papa, 'QA PAPA HOLANDESA MEDIANA PR38', 0, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, base_price_unit_id, base_sale_price, is_qb_active, is_visible_in_qb_catalog)
    values (v_prod_papa, v_legacy_kg, v_legacy_kg, v_legacy_kg, v_legacy_kg, 999, true, true);
  select id into v_allowed_kg from public.qb_product_allowed_units where product_id = v_prod_papa and unit_id = v_legacy_kg and usage_context = 'pedido' and physical_inventory_unit_id is null limit 1;
  if v_allowed_kg is null then
    insert into public.qb_product_allowed_units(product_id, unit_id, usage_context, is_active)
      values (v_prod_papa, v_legacy_kg, 'pedido', true) returning id into v_allowed_kg;
  end if;

  -- Order 1: pending draft (must auto-update on same-day purchase!)
  select created_order_id into strict v_ord_papa from public.create_qb_internal_catalog_order(
    'registered', v_customer, v_location, null, null, null, null, null, null, null, 'QA Papa draft',
    jsonb_build_array(jsonb_build_object('product_id', v_prod_papa, 'allowed_unit_id', v_allowed_kg, 'quantity', 22.5)),
    gen_random_uuid()::text
  );
  select id into strict v_item_id from public.qb_order_items where order_id = v_ord_papa;
  perform public.save_qb_matrix_preparation_with_check_reset(v_item_id, 0, 22.5, true, null, null, null, false, 'original', 'QA Papa', 0, 0, 0, true, false, false, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_papa;
  perform public.finalize_qb_matrix_preparation(v_ord_papa, v_stamp, gen_random_uuid()::text);
  perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(v_item_id, 0, 0, 22.5, true, null, null, null, false, 'original', 'QA Papa externo', 0, 22.5, 0, 0, true, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_papa;
  perform public.confirm_qb_matrix_delivery(v_ord_papa, v_stamp, gen_random_uuid()::text);
  v_rcpt_papa := public.create_qb_receipt_line_draft(v_customer, array[v_ord_papa]);
  select id into strict v_line_id from public.qb_receipt_lines where receipt_id = v_rcpt_papa;
  assert (select cost_base_unit_snapshot from public.qb_receipt_lines where id = v_line_id) is null,
    'Papa draft created before purchase must start with pending (NULL) cost';

  -- Order 2: manual cost override (must NOT be overwritten by same-day purchase!)
  select created_order_id into strict v_ord_papa_manual from public.create_qb_internal_catalog_order(
    'registered', v_customer, v_location, null, null, null, null, null, null, null, 'QA Papa manual',
    jsonb_build_array(jsonb_build_object('product_id', v_prod_papa, 'allowed_unit_id', v_allowed_kg, 'quantity', 5)),
    gen_random_uuid()::text
  );
  select id into strict v_item_id from public.qb_order_items where order_id = v_ord_papa_manual;
  perform public.save_qb_matrix_preparation_with_check_reset(v_item_id, 0, 5, true, null, null, null, false, 'original', 'QA Papa manual', 0, 0, 0, true, false, false, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_papa_manual;
  perform public.finalize_qb_matrix_preparation(v_ord_papa_manual, v_stamp, gen_random_uuid()::text);
  perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(v_item_id, 0, 0, 5, true, null, null, null, false, 'original', 'QA Papa manual ext', 0, 5, 0, 0, true, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_papa_manual;
  perform public.confirm_qb_matrix_delivery(v_ord_papa_manual, v_stamp, gen_random_uuid()::text);
  v_rcpt_manual := public.create_qb_receipt_line_draft(v_customer, array[v_ord_papa_manual]);
  select id into strict v_line_manual from public.qb_receipt_lines where receipt_id = v_rcpt_manual;
  perform public.set_qb_receipt_line_pricing(v_rcpt_manual, jsonb_build_array(jsonb_build_object(
    'line_id', v_line_manual, 'cost_base_unit', 12.5,
    'distance_factor_percent', 0, 'exigency_factor_percent', 0, 'weather_factor_percent', 0, 'extraordinary_factor_percent', 0
  )));

  -- Order 3: issued receipt (must NOT be modified by same-day purchase!)
  select created_order_id into strict v_ord_papa_issued from public.create_qb_internal_catalog_order(
    'registered', v_customer, v_location, null, null, null, null, null, null, null, 'QA Papa issued',
    jsonb_build_array(jsonb_build_object('product_id', v_prod_papa, 'allowed_unit_id', v_allowed_kg, 'quantity', 2)),
    gen_random_uuid()::text
  );
  select id into strict v_item_id from public.qb_order_items where order_id = v_ord_papa_issued;
  perform public.save_qb_matrix_preparation_with_check_reset(v_item_id, 0, 2, true, null, null, null, false, 'original', 'QA Papa issued', 0, 0, 0, true, false, false, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_papa_issued;
  perform public.finalize_qb_matrix_preparation(v_ord_papa_issued, v_stamp, gen_random_uuid()::text);
  perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(v_item_id, 0, 0, 2, true, null, null, null, false, 'original', 'QA Papa issued ext', 0, 2, 0, 0, true, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_papa_issued;
  perform public.confirm_qb_matrix_delivery(v_ord_papa_issued, v_stamp, gen_random_uuid()::text);
  v_rcpt_issued := public.create_qb_receipt_line_draft(v_customer, array[v_ord_papa_issued]);
  select id into strict v_line_issued from public.qb_receipt_lines where receipt_id = v_rcpt_issued;
  perform public.set_qb_receipt_line_pricing(v_rcpt_issued, jsonb_build_array(jsonb_build_object(
    'line_id', v_line_issued, 'cost_base_unit', 15,
    'distance_factor_percent', 0, 'exigency_factor_percent', 0, 'weather_factor_percent', 0, 'extraordinary_factor_percent', 0
  )));
  perform public.emit_qb_receipt(v_rcpt_issued);

  -- NOW confirm same-day purchase: 2 CARGA = 202.5 KG = Bs 1,800 (Bs 8.88888889/KG, Bs 100/@)
  v_purch_papa := public.save_qb_physical_warehouse_purchase(
    null, null,
    jsonb_build_object('product_id', v_prod_papa, 'date', v_today, 'label', 'CARGA', 'quantity', 2, 'unit_cost', 900, 'reference_unit_id', v_arroba_canon, 'reference_price', 100, 'reference_price_origin', 'calculated', 'notes', 'QA Papa 202.5 KG'),
    202.5, v_kg_canon
  );
  perform public.confirm_qb_warehouse_purchase_draft(v_purch_papa);

  -- 3 pending external deliveries (22.5 + 5 + 2 = 29.5 KG) are automatically reconciled
  -- against the 202.5 KG purchase, leaving 1 consolidated balance row = 173 KG.
  select count(*), max(quantity) into v_bal_count, v_bal_qty
    from public.get_qb_physical_inventory_balances(array[v_prod_papa]);
  assert v_bal_count = 1 and v_bal_qty = 173,
    'Papa Holandesa Mediana must have 1 consolidated balance = 173 KG (202.5 - 29.5 reconciled), got count=' || v_bal_count || ' qty=' || v_bal_qty;

  -- Pending draft MUST have refreshed automatically (no fake FIFO if external, or real FIFO if reconciled!)
  assert (select cost_source from public.qb_receipt_lines where id = v_line_id) in ('purchase_reference', 'fifo'),
    'Papa draft created before same-day purchase must auto-refresh cost_source';
  assert abs((select cost_base_unit_snapshot from public.qb_receipt_lines where id = v_line_id) - 8.88888889) < 0.0001,
    'Papa draft cost must be Bs 8.88888889/KG';
  -- Manual draft MUST stay untouched at 12.5
  assert (select cost_source from public.qb_receipt_lines where id = v_line_manual) = 'manual'
     and (select cost_base_unit_snapshot from public.qb_receipt_lines where id = v_line_manual) = 12.5,
    'Manual override must NOT be overwritten by same-day purchase';
  -- Issued receipt MUST stay untouched at 15
  assert (select cost_base_unit_snapshot from public.qb_receipt_lines where id = v_line_issued) = 15,
    'Issued receipt must NOT be modified by same-day purchase';

  -- B2: Pimentón Rojo (legacy_5 UNIDAD, stock 0) + CAJA 11.25 KG = Bs 200 & CAJA 20 KG = Bs 100
  -- Create a UNIDAD external delivery + draft receipt BEFORE the KG purchase to verify pure
  -- cost_source = 'purchase_reference' (actual_weight) auto-refresh without moving UNIDAD stock.
  insert into public.products(id, name, stock_current, stock_minimum, purchase_price, sale_price, is_active, is_sellable)
    values (v_prod_pimenton, 'QA PIMENTON ROJO PR38', 0, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, is_qb_active, is_visible_in_qb_catalog)
    values (v_prod_pimenton, v_legacy_unit, v_legacy_unit, v_legacy_unit, true, true);
  declare
    v_allowed_pr_unit uuid;
    v_ord_pr uuid;
    v_rcpt_pr uuid;
    v_line_pr uuid;
  begin
    select id into v_allowed_pr_unit from public.qb_product_allowed_units
      where product_id = v_prod_pimenton and unit_id = v_legacy_unit and usage_context = 'pedido' and physical_inventory_unit_id is null limit 1;
    if v_allowed_pr_unit is null then
      insert into public.qb_product_allowed_units(product_id, unit_id, usage_context, is_active)
        values (v_prod_pimenton, v_legacy_unit, 'pedido', true) returning id into v_allowed_pr_unit;
    end if;
    select created_order_id into strict v_ord_pr from public.create_qb_internal_catalog_order(
      'registered', v_customer, v_location, null, null, null, null, null, null, null, 'QA Pimenton Rojo draft',
      jsonb_build_array(jsonb_build_object('product_id', v_prod_pimenton, 'allowed_unit_id', v_allowed_pr_unit, 'quantity', 15)),
      gen_random_uuid()::text
    );
    select id into strict v_item_id from public.qb_order_items where order_id = v_ord_pr;
    perform public.save_qb_matrix_preparation_with_check_reset(v_item_id, 0, 15, true, 2.721552, v_kg_canon, 1, false, 'original', 'QA PR', 0, 0, 0, true, false, false, gen_random_uuid()::text);
    select updated_at into v_stamp from public.qb_orders where id = v_ord_pr;
    perform public.finalize_qb_matrix_preparation(v_ord_pr, v_stamp, gen_random_uuid()::text);
    perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(v_item_id, 0, 0, 15, true, 2.721552, v_kg_canon, 1, false, 'original', 'QA PR ext', 0, 15, 0, 0, true, gen_random_uuid()::text);
    select updated_at into v_stamp from public.qb_orders where id = v_ord_pr;
    perform public.confirm_qb_matrix_delivery(v_ord_pr, v_stamp, gen_random_uuid()::text);
    v_rcpt_pr := public.create_qb_receipt_line_draft(v_customer, array[v_ord_pr]);
    select id into strict v_line_pr from public.qb_receipt_lines where receipt_id = v_rcpt_pr;
    assert (select cost_base_unit_snapshot from public.qb_receipt_lines where id = v_line_pr) is null,
      'Pimenton Rojo draft created before purchase must start pending (NULL)';

    v_purch_pimenton := public.save_qb_physical_warehouse_purchase(
      null, null,
      jsonb_build_object('product_id', v_prod_pimenton, 'date', v_today, 'label', 'CAJA', 'quantity', 1, 'unit_cost', 200, 'notes', 'QA Pimenton Rojo 11.25 KG'),
      11.25, v_kg_canon
    );
    perform public.confirm_qb_warehouse_purchase_draft(v_purch_pimenton);
    select count(*) into v_bal_count from public.get_qb_physical_inventory_balances(array[v_prod_pimenton]);
    assert v_bal_count = 2, 'Pimenton Rojo must keep UNIDAD and KG separated';
    -- UNIDAD stock must remain untouched (0) and KG lot remains 11.25 KG
    assert (select quantity from public.get_qb_physical_inventory_balances(array[v_prod_pimenton]) where basis = 'original') = 0,
      'KG purchase must NOT move UNIDAD stock on Pimenton Rojo';
    assert (select quantity from public.get_qb_physical_inventory_balances(array[v_prod_pimenton]) where basis = 'physical_lots') = 11.25,
      'KG lot on Pimenton Rojo must remain 11.25 KG without fake FIFO deduction';
    -- Draft receipt line MUST auto-refresh via pure purchase_reference / actual_weight
    assert (select cost_source from public.qb_receipt_lines where id = v_line_pr) = 'purchase_reference',
      'Pimenton Rojo draft must refresh as pure purchase_reference, got ' || coalesce((select cost_source from public.qb_receipt_lines where id = v_line_pr), 'NULL');
    assert (select cost_basis_snapshot from public.qb_receipt_lines where id = v_line_pr) = 'actual_weight',
      'Pimenton Rojo draft must use actual_weight basis';
    assert abs((select cost_rate_snapshot from public.qb_receipt_lines where id = v_line_pr) - 17.77777778) < 0.0001,
      'Pimenton Rojo draft rate must be Bs 17.77777778/KG';
  end;

  select * into v_ref from private.resolve_same_day_purchase_reference_cost(
    v_prod_pimenton, v_legacy_unit, 15, 2.721552, v_today, v_today
  );
  assert v_ref.cost_basis = 'actual_weight' and abs(v_ref.cost_rate - 17.77777778) < 0.0001,
    'Pimenton Rojo 11.25 KG / Bs 200 must resolve to Bs 17.77777778/KG';

  -- Acceptance case: 1 CAJA = 20 KG = Bs 100 -> Bs 5/KG (Bs 56.25/@)
  v_purch_pimenton_20 := public.save_qb_physical_warehouse_purchase(
    null, null,
    jsonb_build_object('product_id', v_prod_pimenton, 'date', v_today + 1, 'label', 'CAJA', 'quantity', 1, 'unit_cost', 100, 'notes', 'QA Pimenton 20 KG'),
    20, v_kg_canon
  );
  perform public.confirm_qb_warehouse_purchase_draft(v_purch_pimenton_20);
  select * into v_ref from private.resolve_same_day_purchase_reference_cost(
    v_prod_pimenton, v_legacy_unit, 10, 4.0, v_today + 1, v_today + 1
  );
  assert v_ref.cost_basis = 'actual_weight' and v_ref.cost_rate = 5 and round(v_ref.cost_total_input, 2) = 20,
    'Pimenton 20 KG / Bs 100 must resolve to Bs 5/KG and 4 KG = Bs 20';

  -- B3: Pimentón Verde historical FIFO lot (26/11/2026: 120 UNIDAD = Bs 80 -> 0.66666667/UNIDAD)
  insert into public.products(id, name, stock_current, stock_minimum, purchase_price, sale_price, is_active, is_sellable)
    values (v_prod_pimenton_verde, 'QA PIMENTON VERDE PR38', 0, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, base_price_unit_id, base_sale_price, is_qb_active, is_visible_in_qb_catalog)
    values (v_prod_pimenton_verde, v_unit_canon, v_unit_canon, v_unit_canon, v_unit_canon, 5, true, true);
  select id into v_allowed_unit from public.qb_product_allowed_units where product_id = v_prod_pimenton_verde and unit_id = v_unit_canon and usage_context = 'pedido' and physical_inventory_unit_id is null limit 1;
  if v_allowed_unit is null then
    insert into public.qb_product_allowed_units(product_id, unit_id, usage_context, is_active)
      values (v_prod_pimenton_verde, v_unit_canon, 'pedido', true) returning id into v_allowed_unit;
  end if;

  v_purch_pv := public.save_qb_physical_warehouse_purchase(
    null, null,
    jsonb_build_object('product_id', v_prod_pimenton_verde, 'date', '2026-11-26', 'label', 'SACO', 'quantity', 1, 'unit_cost', 80, 'notes', 'Lote histórico 26/11/2026'),
    120, v_unit_canon
  );
  perform public.confirm_qb_warehouse_purchase_draft(v_purch_pv);
  update public.inventory_lots set received_at = '2026-11-26T15:00:00Z'::timestamptz where product_id = v_prod_pimenton_verde;

  select created_order_id into strict v_ord_pv from public.create_qb_internal_catalog_order(
    'registered', v_customer, v_location, null, null, null, null, null, null, null, 'QA Pimenton Verde',
    jsonb_build_array(jsonb_build_object('product_id', v_prod_pimenton_verde, 'allowed_unit_id', v_allowed_unit, 'quantity', 20)),
    gen_random_uuid()::text
  );
  select id into strict v_item_id from public.qb_order_items where order_id = v_ord_pv;
  perform public.save_qb_matrix_preparation_with_check_reset(v_item_id, 0, 20, true, 3.628736, v_kg_canon, 1, false, 'original', 'QA PV', 0, 0, 0, true, false, false, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_pv;
  perform public.finalize_qb_matrix_preparation(v_ord_pv, v_stamp, gen_random_uuid()::text);
  perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(v_item_id, 0, 0, 20, true, 3.628736, v_kg_canon, 1, false, 'original', 'QA PV', 20, 0, 0, 0, true, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_pv;
  perform public.confirm_qb_matrix_delivery(v_ord_pv, v_stamp, gen_random_uuid()::text);
  v_rcpt_pv := public.create_qb_receipt_line_draft(v_customer, array[v_ord_pv]);

  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_pimenton_verde]) where basis = 'original';
  assert v_bal_qty = 100, 'Pimenton Verde must leave 100 UNIDAD after 120 - 20, got ' || v_bal_qty;
  assert abs((select cost_base_unit_snapshot from public.qb_receipt_lines where receipt_id = v_rcpt_pv) - 0.66666667) < 0.0001,
    'Pimenton Verde FIFO cost must be 0.66666667 Bs/UNIDAD';
  select * into v_fifo_ctx from public.get_qb_receipt_lines_fifo_context(array[v_rcpt_pv]);
  assert v_fifo_ctx.fifo_lots_summary like '%26/11/2026%',
    'FIFO summary must display lot date 26/11/2026, got ' || coalesce(v_fifo_ctx.fifo_lots_summary, 'NULL');

  -- B4: Naranja 200 entered - 50 out = 150, merma 20 = 130, idempotency, negative guard, reset to 0
  insert into public.products(id, name, stock_current, stock_minimum, purchase_price, sale_price, is_active, is_sellable)
    values (v_prod_naranja, 'QA NARANJA PR38', 0, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, is_qb_active)
    values (v_prod_naranja, v_unit_canon, v_unit_canon, v_unit_canon, true);

  v_mv_id := public.register_qb_stock_adjustment(v_prod_naranja, null, 'entrada', 200, 0, 0.55, 'Ingreso QA inicial', null, v_key1);
  assert v_mv_id = v_key1;
  perform public.register_qb_stock_adjustment(v_prod_naranja, null, 'salida', 50, 200, null, 'Entrega simulada QA', null, v_key2);
  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_naranja]) where basis = 'original';
  assert v_bal_qty = 150, 'Naranja must be 150 after 200 - 50, got ' || v_bal_qty;

  perform public.register_qb_stock_adjustment(v_prod_naranja, null, 'merma', 20, 150, null, 'Productos dañados', 'QA merma', v_key3);
  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_naranja]) where basis = 'original';
  assert v_bal_qty = 130, 'Naranja must be 130 after merma 20, got ' || v_bal_qty;

  assert public.register_qb_stock_adjustment(v_prod_naranja, null, 'merma', 20, 150, null, 'Productos dañados', 'QA merma', v_key3) = v_key3;
  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_naranja]) where basis = 'original';
  assert v_bal_qty = 130, 'Idempotent retry must not double-deduct';

  v_failed := false;
  begin
    perform public.register_qb_stock_adjustment(v_prod_naranja, null, 'merma', 200, 130, null, 'Excede stock', null, gen_random_uuid());
  exception when others then v_failed := true; end;
  assert v_failed, 'Negative stock must be rejected';

  v_failed := false;
  begin
    perform public.register_qb_stock_adjustment(v_prod_naranja, null, 'merma', 5, 150, null, 'Saldo obsoleto', null, gen_random_uuid());
  exception when sqlstate '40001' then v_failed := true; end;
  assert v_failed, 'Stale expected_stock must raise 40001';

  perform public.register_qb_stock_adjustment(v_prod_naranja, null, 'ajuste', 0, 130, null, 'Restablecimiento físico a cero', null, v_key_reset);
  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_naranja]) where basis = 'original';
  assert v_bal_qty = 0, 'Reset to zero must leave 0 balance';

  v_kardex := public.get_qb_inventory_kardex(null, null, v_prod_naranja, 'all', null, 'desc', 50, 0);
  assert (v_kardex -> 'summary' -> 'products' -> 0 ->> 'waste')::numeric = 20, 'Kardex summary must show waste = 20';

  -- B5: Zanahoria (LIBRA) with no lot/purchase stays pending (NULL cost)
  insert into public.products(id, name, stock_current, stock_minimum, purchase_price, sale_price, is_active, is_sellable)
    values (v_prod_zanahoria, 'QA ZANAHORIA PR38', 0, 0, 99, 99, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, base_price_unit_id, base_sale_price, is_qb_active, is_visible_in_qb_catalog)
    values (v_prod_zanahoria, v_legacy_libra, v_legacy_libra, v_legacy_libra, v_legacy_libra, 99, true, true);
  select id into v_allowed_libra from public.qb_product_allowed_units where product_id = v_prod_zanahoria and unit_id = v_legacy_libra and usage_context = 'pedido' and physical_inventory_unit_id is null limit 1;
  if v_allowed_libra is null then
    insert into public.qb_product_allowed_units(product_id, unit_id, usage_context, is_active)
      values (v_prod_zanahoria, v_legacy_libra, 'pedido', true) returning id into v_allowed_libra;
  end if;
  select created_order_id into strict v_ord_zan from public.create_qb_internal_catalog_order(
    'registered', v_customer, v_location, null, null, null, null, null, null, null, 'QA Zanahoria',
    jsonb_build_array(jsonb_build_object('product_id', v_prod_zanahoria, 'allowed_unit_id', v_allowed_libra, 'quantity', 5)),
    gen_random_uuid()::text
  );
  select id into strict v_item_id from public.qb_order_items where order_id = v_ord_zan;
  perform public.save_qb_matrix_preparation_with_check_reset(v_item_id, 0, 5, true, null, null, null, false, 'original', 'QA Zan', 0, 0, 0, true, false, false, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_zan;
  perform public.finalize_qb_matrix_preparation(v_ord_zan, v_stamp, gen_random_uuid()::text);
  perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(v_item_id, 0, 0, 5, true, null, null, null, false, 'original', 'QA Zan ext', 0, 5, 0, 0, true, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_zan;
  perform public.confirm_qb_matrix_delivery(v_ord_zan, v_stamp, gen_random_uuid()::text);
  v_rcpt_zan := public.create_qb_receipt_line_draft(v_customer, array[v_ord_zan]);
  assert (select cost_base_unit_snapshot from public.qb_receipt_lines where receipt_id = v_rcpt_zan) is null,
    'Zanahoria without lot/purchase must stay pending without inheriting master tariff';

  -- B6: Unknown historical lot guard: delivery consuming unknown lot must NOT borrow same-day purchase reference
  insert into public.products(id, name, stock_current, stock_minimum, purchase_price, sale_price, is_active, is_sellable)
    values (v_prod_unknown_fifo, 'QA UNKNOWN FIFO GUARD PR38', 0, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, base_price_unit_id, base_sale_price, is_qb_active, is_visible_in_qb_catalog)
    values (v_prod_unknown_fifo, v_kg_canon, v_kg_canon, v_kg_canon, v_kg_canon, 50, true, true);
  perform public.register_qb_stock_adjustment(v_prod_unknown_fifo, null, 'entrada', 5, 0, null, 'Saldo histórico sin costo', null, gen_random_uuid());
  select id into v_allowed_arroba from public.qb_product_allowed_units where product_id = v_prod_unknown_fifo and unit_id = v_kg_canon and usage_context = 'pedido' and physical_inventory_unit_id is null limit 1;
  if v_allowed_arroba is null then
    insert into public.qb_product_allowed_units(product_id, unit_id, usage_context, is_active)
      values (v_prod_unknown_fifo, v_kg_canon, 'pedido', true) returning id into v_allowed_arroba;
  end if;
  select created_order_id into strict v_ord_unk from public.create_qb_internal_catalog_order(
    'registered', v_customer, v_location, null, null, null, null, null, null, null, 'QA unk FIFO',
    jsonb_build_array(jsonb_build_object('product_id', v_prod_unknown_fifo, 'allowed_unit_id', v_allowed_arroba, 'quantity', 2)),
    gen_random_uuid()::text
  );
  select id into strict v_item_id from public.qb_order_items where order_id = v_ord_unk;
  perform public.save_qb_matrix_preparation_with_check_reset(v_item_id, 0, 2, true, null, null, null, false, 'original', 'QA unk', 0, 0, 0, true, false, false, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_unk;
  perform public.finalize_qb_matrix_preparation(v_ord_unk, v_stamp, gen_random_uuid()::text);
  perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(v_item_id, 0, 0, 2, true, null, null, null, false, 'original', 'QA unk', 2, 0, 0, 0, true, gen_random_uuid()::text);
  select updated_at into v_stamp from public.qb_orders where id = v_ord_unk;
  perform public.confirm_qb_matrix_delivery(v_ord_unk, v_stamp, gen_random_uuid()::text);
  v_rcpt_unk := public.create_qb_receipt_line_draft(v_customer, array[v_ord_unk]);

  v_purch_unk := public.save_qb_physical_warehouse_purchase(
    null, null,
    jsonb_build_object('product_id', v_prod_unknown_fifo, 'date', v_today, 'label', 'KG', 'quantity', 1, 'unit_cost', 10, 'notes', 'Compra posterior mismo día'),
    1, v_kg_canon
  );
  perform public.confirm_qb_warehouse_purchase_draft(v_purch_unk);
  assert (select cost_base_unit_snapshot from public.qb_receipt_lines where receipt_id = v_rcpt_unk) is null,
    'Unknown FIFO consumption must NOT borrow same-day purchase reference cost';

  -- ==========================================================================
  -- SECTION C: Permissions
  -- ==========================================================================
  perform set_config('request.jwt.claim.sub', v_supervisor::text, true);
  v_failed := false;
  begin
    perform public.register_qb_stock_adjustment(v_prod_papa, null, 'merma', 1, 202.5, null, 'Intento supervisor', null, gen_random_uuid());
  exception when sqlstate '42501' then v_failed := true; end;
  assert v_failed, 'Supervisor must be blocked with 42501';

  raise notice 'ALL meeting 2026-12-31 / PR #38 SQL contract assertions PASSED';
end;
$$;

rollback;
