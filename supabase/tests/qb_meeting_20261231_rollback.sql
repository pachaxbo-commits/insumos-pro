-- SQL rollback verification contract for meeting corrections (2026-12-31).
-- Must execute inside a transaction that ALWAYS ends with ROLLBACK.
-- Run ONLY in isolated local/QA databases, NEVER in Production.

begin;

do $$
declare
  v_admin uuid := gen_random_uuid();
  v_supervisor uuid := gen_random_uuid();
  v_kg_canon uuid;
  v_unit_canon uuid;
  v_legacy_kg uuid;
  v_legacy_unit uuid;
  v_prod_papa uuid := gen_random_uuid();
  v_prod_pimenton uuid := gen_random_uuid();
  v_prod_naranja uuid := gen_random_uuid();
  v_key1 uuid := gen_random_uuid();
  v_key2 uuid := gen_random_uuid();
  v_key3 uuid := gen_random_uuid();
  v_key_reset uuid := gen_random_uuid();
  v_receipt_papa uuid;
  v_receipt_pimenton uuid;
  v_receipt_naranja uuid;
  v_bal_count integer;
  v_bal_qty numeric;
  v_mv_id uuid;
  v_failed boolean := false;
  v_ref record;
  v_kardex jsonb;
begin
  -- Test identities (rollback removes everything)
  insert into auth.users(id, email) values (v_admin, 'qa-admin-20261231@qa.invalid'), (v_supervisor, 'qa-sup-20261231@qa.invalid');
  insert into public.profiles(id, full_name, role, is_active) values
    (v_admin, 'Admin QA 20261231', 'administrador', true),
    (v_supervisor, 'Supervisor QA 20261231', 'supervisor', true);

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);

  select id into strict v_kg_canon from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'peso' and u.code = 'kg' limit 1;
  select id into strict v_unit_canon from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'unidad' and u.code = 'unidad' limit 1;
  select id into v_legacy_kg from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'legacy_dump' and upper(trim(u.symbol)) = 'KG' limit 1;
  select id into v_legacy_unit from public.qb_units u join public.qb_unit_dimensions d on d.id = u.dimension_id where d.code = 'legacy_dump' and upper(trim(u.symbol)) = 'UNIDAD' limit 1;

  if v_legacy_kg is null then v_legacy_kg := v_kg_canon; end if;
  if v_legacy_unit is null then v_legacy_unit := v_unit_canon; end if;

  -- Check canonical helpers never merge KG and UNIDAD
  assert private.qb_canonical_physical_unit_id(v_legacy_kg) = v_kg_canon, 'legacy KG must map to canonical kg';
  assert private.qb_canonical_physical_unit_id(v_legacy_unit) = v_unit_canon, 'legacy UNIDAD must map to canonical unidad';
  assert private.qb_canonical_physical_unit_id(v_legacy_kg) <> private.qb_canonical_physical_unit_id(v_legacy_unit), 'KG and UNIDAD must stay separate';

  -- Setup Papa Holandesa Mediana (original legacy_1 KG, stock 0)
  insert into public.products(id, name, stock_current, stock_min, purchase_price, sale_price, is_active, is_sellable)
  values (v_prod_papa, 'QA PAPA HOLANDESA MEDIANA 20261231', 0, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, is_qb_active)
  values (v_prod_papa, v_legacy_kg, v_legacy_kg, v_legacy_kg, true);

  -- Setup Pimentón Rojo (original legacy_5 UNIDAD, stock 0)
  insert into public.products(id, name, stock_current, stock_min, purchase_price, sale_price, is_active, is_sellable)
  values (v_prod_pimenton, 'QA PIMENTON ROJO 20261231', 0, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, is_qb_active)
  values (v_prod_pimenton, v_legacy_unit, v_legacy_unit, v_legacy_unit, true);

  -- Setup Naranja (original UNIDAD, 200 entered - 50 delivered = 150)
  insert into public.products(id, name, stock_current, stock_min, purchase_price, sale_price, is_active, is_sellable)
  values (v_prod_naranja, 'QA NARANJA 20261231', 0, 0, 0, 0, true, true);
  insert into public.qb_product_unit_settings(product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id, is_qb_active)
  values (v_prod_naranja, v_unit_canon, v_unit_canon, v_unit_canon, true);

  -- 1. Purchase 202.5 KG of Papa via save_qb_physical_warehouse_purchase -> MUST stay in original pool (no duplicate!)
  v_receipt_papa := public.save_qb_physical_warehouse_purchase(
    null, null,
    jsonb_build_object('product_id', v_prod_papa, 'date', '2026-12-27', 'label', 'CARGA', 'quantity', 2, 'unit_cost', 900, 'notes', 'QA consolidation'),
    202.5, v_kg_canon
  );
  perform public.confirm_qb_warehouse_purchase_draft(v_receipt_papa);

  select count(*), max(quantity) into v_bal_count, v_bal_qty
    from public.get_qb_physical_inventory_balances(array[v_prod_papa]);
  assert v_bal_count = 1, 'Papa Holandesa Mediana must have exactly 1 consolidated balance row, got ' || v_bal_count;
  assert v_bal_qty = 202.5, 'Papa consolidated balance must be 202.5 KG, got ' || v_bal_qty;

  -- 2. Purchase 1 CAJA = 20 KG = Bs 100 of Pimentón Rojo -> MUST stay separate from UNIDAD (5 Bs/KG, 56.25 Bs/@)
  v_receipt_pimenton := public.save_qb_physical_warehouse_purchase(
    null, null,
    jsonb_build_object('product_id', v_prod_pimenton, 'date', '2026-12-27', 'label', 'CAJA', 'quantity', 1, 'unit_cost', 100, 'notes', 'QA pimenton caja 20kg'),
    20, v_kg_canon
  );
  perform public.confirm_qb_warehouse_purchase_draft(v_receipt_pimenton);

  select count(*) into v_bal_count from public.get_qb_physical_inventory_balances(array[v_prod_pimenton]);
  assert v_bal_count = 2, 'Pimenton Rojo must keep UNIDAD and KG strictly separated';

  -- Check same-day purchase reference calculation for Pimentón Rojo (1 caja = 20 KG = Bs 100 -> 5 Bs/KG)
  select * into v_ref from private.resolve_same_day_purchase_reference_cost(
    v_prod_pimenton, v_legacy_unit, 10, 4.0, '2026-12-27'::date, '2026-12-27'::date
  );
  assert v_ref.purchase_line_id is not null, 'Must find same-day purchase reference';
  assert v_ref.cost_basis = 'actual_weight', 'Must use actual_weight basis for UNIDAD delivery vs KG purchase';
  assert v_ref.cost_rate = 5, 'Cost rate must be Bs 5/KG, got ' || v_ref.cost_rate;
  assert round(v_ref.cost_total_input, 2) = 20, '4 KG * Bs 5/KG must equal Bs 20';

  -- 3. Naranja 200 entered, 50 out = 150, merma 20 = 130, idempotency, negative guard, reset to 0
  v_mv_id := public.register_qb_stock_adjustment(v_prod_naranja, null, 'entrada', 200, 0, 0.55, 'Ingreso QA inicial', null, v_key1);
  assert v_mv_id = v_key1;
  perform public.register_qb_stock_adjustment(v_prod_naranja, null, 'salida', 50, 200, null, 'Entrega simulada QA', null, v_key2);
  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_naranja]) where basis = 'original';
  assert v_bal_qty = 150, 'Naranja must be 150 after 200 - 50, got ' || v_bal_qty;

  -- Merma parcial: 150 - 20 = 130
  perform public.register_qb_stock_adjustment(v_prod_naranja, null, 'merma', 20, 150, null, 'Productos dañados', 'QA merma', v_key3);
  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_naranja]) where basis = 'original';
  assert v_bal_qty = 130, 'Naranja must be 130 after merma 20, got ' || v_bal_qty;

  -- Idempotency retry returns same id without double-deducting
  assert public.register_qb_stock_adjustment(v_prod_naranja, null, 'merma', 20, 150, null, 'Productos dañados', 'QA merma', v_key3) = v_key3;
  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_naranja]) where basis = 'original';
  assert v_bal_qty = 130, 'Idempotent retry must not double-deduct';

  -- Negative stock must fail
  v_failed := false;
  begin
    perform public.register_qb_stock_adjustment(v_prod_naranja, null, 'merma', 200, 130, null, 'Excede stock', null, gen_random_uuid());
  exception when others then v_failed := true; end;
  assert v_failed, 'Negative stock must be rejected';

  -- Stale expected_stock must fail (40001)
  v_failed := false;
  begin
    perform public.register_qb_stock_adjustment(v_prod_naranja, null, 'merma', 5, 150, null, 'Saldo obsoleto', null, gen_random_uuid());
  exception when sqlstate '40001' then v_failed := true; end;
  assert v_failed, 'Stale expected_stock must raise 40001';

  -- Reset to zero audited
  perform public.register_qb_stock_adjustment(v_prod_naranja, null, 'ajuste', 0, 130, null, 'Restablecimiento físico a cero', null, v_key_reset);
  select quantity into v_bal_qty from public.get_qb_physical_inventory_balances(array[v_prod_naranja]) where basis = 'original';
  assert v_bal_qty = 0, 'Reset to zero must leave 0 balance';

  -- Kardex must reflect merma = 20
  v_kardex := public.get_qb_inventory_kardex(null, null, v_prod_naranja, 'all', null, 'desc', 50, 0);
  assert (v_kardex -> 'summary' -> 'products' -> 0 ->> 'waste')::numeric = 20, 'Kardex summary must show waste = 20';

  -- Supervisor cannot adjust stock (42501)
  perform set_config('request.jwt.claim.sub', v_supervisor::text, true);
  v_failed := false;
  begin
    perform public.register_qb_stock_adjustment(v_prod_papa, null, 'merma', 1, 202.5, null, 'Intento supervisor', null, gen_random_uuid());
  exception when sqlstate '42501' then v_failed := true; end;
  assert v_failed, 'Supervisor must be blocked with 42501';

  raise notice 'ALL meeting 2026-12-31 SQL contract assertions PASSED';
end;
$$;

rollback;
