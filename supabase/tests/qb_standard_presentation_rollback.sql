-- Ejecutar exclusivamente en QA local. Todos los datos son sintéticos.
\set ON_ERROR_STOP on
begin;

create function pg_temp.check_true(p_value boolean, p_message text) returns void
language plpgsql as $$ begin
  if p_value is distinct from true then raise exception '%', p_message; end if;
end $$;

do $$
declare
  v_actor uuid := gen_random_uuid();
  v_inventory uuid := gen_random_uuid();
  v_customer uuid := gen_random_uuid();
  v_location uuid := gen_random_uuid();
  v_product uuid := gen_random_uuid();
  v_count_product uuid := gen_random_uuid();
  v_kg uuid;
  v_box uuid;
  v_fixed uuid;
  v_allowed uuid;
  v_variable uuid;
  v_purchase_unit uuid;
  v_purchase uuid;
  v_purchase_line uuid;
  v_order uuid;
  v_item uuid;
  v_result text;
  v_preview jsonb;
  v_case integer;
  v_quantity integer;
  v_expected numeric;
  v_before_stock numeric;
  v_stamp timestamptz;
  v_receipt uuid;
  v_receipt_line uuid;
  v_rate numeric;
  v_confirm_key text;
  v_updated_at timestamptz;
begin
  insert into auth.users(id,email) values
    (v_actor, v_actor || '@example.test'), (v_customer, v_customer || '@example.test'),
    (v_inventory, v_inventory || '@example.test');
  insert into public.profiles(id,role,is_active,full_name) values (v_actor,'administrador',true,'QA Presentaciones'), (v_inventory,'inventario',true,'QA Bodega')
  on conflict (id) do update set role = excluded.role, is_active = true;
  insert into public.customer_accounts(id,email,full_name,business_name,responsible_name,phone,is_active)
    values(v_customer,v_customer || '@example.test','Cliente QA','Cliente QA','Cliente QA','+59170000001',true);
  insert into public.qb_customer_locations(id,customer_account_id,label,address,is_primary,is_active)
    values(v_location,v_customer,'QA','Dirección QA',true,true);
  insert into public.qb_unit_dimensions(code,name,base_unit_code) values
    ('peso','Peso','kg'), ('discreto','Conteo','unidad') on conflict (code) do nothing;
  insert into public.qb_units(dimension_id,code,name,symbol,conversion_factor_to_base,is_base)
    select id,'kg','Kilogramo','KG',1,true from public.qb_unit_dimensions where code='peso' and not exists(select 1 from public.qb_units where code='kg');
  select id into strict v_kg from public.qb_units where code = 'kg';
  select id into v_box from public.qb_units where upper(symbol) = 'CAJA' and is_active limit 1;
  if v_box is null then
    insert into public.qb_units(dimension_id,code,name,symbol,conversion_factor_to_base,is_base)
    select id,'qa_caja','Caja QA','CAJA',1,false from public.qb_unit_dimensions where code='discreto'
    returning id into v_box;
  end if;
  insert into public.products(id,name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable,controls_actual_weight)
    values(v_product,'Tomate QA presentaciones',0,0,0,10,true,true,true);
  insert into public.qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,base_sale_price,is_qb_active,is_visible_in_qb_catalog)
    values(v_product,v_kg,v_kg,v_kg,v_kg,10,true,true);
  insert into public.products(id,name,stock_current,stock_minimum,purchase_price,sale_price,is_active)
    values(v_count_product,'Producto discreto QA',8,0,0,0,true);
  insert into public.qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,is_qb_active)
    values(v_count_product,v_box,v_box,v_box,v_box,true);
  insert into public.qb_product_allowed_units(product_id,usage_context,unit_id)
    values(v_product,'pedido',v_box) returning id into v_variable;
  select id into v_purchase_unit from public.qb_product_allowed_units
    where product_id=v_product and usage_context='recepcion' and unit_id=v_kg;
  if v_purchase_unit is null then
    insert into public.qb_product_allowed_units(product_id,usage_context,unit_id)
      values(v_product,'recepcion',v_kg) returning id into v_purchase_unit;
  end if;

  perform set_config('request.jwt.claim.sub',v_actor::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',v_actor,'role','authenticated')::text,true);
  set local role authenticated;
  begin
    perform public.save_qb_product_with_units(
      v_count_product,false,'Producto discreto QA',null,null,v_kg,v_kg,v_kg,
      0,null,null,false,true,null,0,1,1,true);
    raise exception 'QA_INVENTORY_UNIT_CHANGE_ALLOWED';
  exception when others then
    if sqlerrm not ilike '%saldo o movimientos%' then raise; end if;
  end;
  v_fixed := public.save_qb_product_presentation(v_product,null,null,'Caja de tomate','CAJA',22.5,true,true,true,true);
  select id into strict v_allowed from public.qb_product_allowed_units where presentation_id=v_fixed and usage_context='pedido' and is_active;
  perform pg_temp.check_true((select count(*) from public.qb_product_allowed_units where presentation_id=v_fixed and is_active) = 3, 'Faltan los contextos');
  perform public.save_qb_product_presentation(v_product,null,null,'Saco de tomate','SACO',30,false,true,false,true);
  insert into public.qb_product_presentation_tariffs(presentation_id,amount) values(v_fixed,47);
  reset role;

  v_purchase := public.create_qb_warehouse_purchase_draft(
    current_date,v_product,v_purchase_unit,'universal_unit',v_kg,null,'KG',
    200,v_kg,'KG',200,1,14,2800,v_kg,14,'manual',null,'peso','{}'::jsonb);
  select id into strict v_purchase_line from public.qb_merchandise_receipt_lines where receipt_id=v_purchase;
  perform public.set_warehouse_purchase_actual_quantity(v_purchase_line,200);
  perform public.confirm_qb_warehouse_purchase_draft(v_purchase);

  for v_case in 1..4 loop
    v_quantity := case when v_case = 4 then 2 else v_case end;
    v_expected := v_quantity * 22.5;

    select created_order_id,result_code into strict v_order,v_result
    from public.create_qb_internal_catalog_order(
      'registered',v_customer,v_location,null,null,null,null,null,null,null,
      'Fixture QA',jsonb_build_array(jsonb_build_object(
        'product_id',v_product,'allowed_unit_id',case when v_case = 4 then v_variable else v_allowed end,
        'quantity',v_quantity)),gen_random_uuid()::text);
    perform pg_temp.check_true(v_result = 'created', format('Pedido no creado: %s',v_result));
    select id into strict v_item from public.qb_order_items where order_id=v_order;
    v_rate := case when v_case = 1 then 47 else 53 end;
    if v_case = 1 then
      update public.qb_product_presentation_tariffs set amount=53 where presentation_id=v_fixed;
    end if;
    select stock_current into strict v_before_stock from public.products where id=v_product;
    perform public.save_qb_matrix_preparation_with_check_reset(
      v_item,0,v_quantity,true,null,null,null,false,'original','',0,0,0,false,false,false,gen_random_uuid()::text);
    perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(
      v_item,0,0,v_quantity,true,null,null,null,false,'original','',0,0,0,0,false,gen_random_uuid()::text);

    if (select physical_measurement_required from public.qb_order_items where id=v_item) then
      begin
        perform public.confirm_qb_matrix_delivery(v_order,
          (select updated_at from public.qb_orders where id=v_order),gen_random_uuid()::text);
        raise exception 'QA_MISSING_WEIGHT_NOT_BLOCKED';
      exception when others then
        if sqlerrm not ilike '%peso%' then raise; end if;
      end;
      v_preview := public.review_qb_standard_presentation(v_item,v_fixed);
      perform pg_temp.check_true((v_preview->>'requested_base')::numeric = 45, 'Corrección: vista previa distinta de 45 KG');
      begin
        perform public.review_qb_standard_presentation(v_item,v_fixed,true,
          v_preview || '{"preparation_version":0}'::jsonb,'Revisión desactualizada');
        raise exception 'QA_STALE_PREVIEW_ACCEPTED';
      exception when others then
        if sqlerrm not ilike '%vista previa%' then raise; end if;
      end;
      perform public.review_qb_standard_presentation(v_item,v_fixed,true,v_preview,'Mica confirmó cantidad estándar en fixture QA');
      perform pg_temp.check_true((select preparation_check from public.qb_order_preparation_items where order_item_id=v_item), 'Se perdió check de preparación');
      perform pg_temp.check_true((select delivery_check from public.qb_order_delivery_items where order_item_id=v_item), 'Se perdió check de entrega');
      perform pg_temp.check_true((select count(*)=1 from public.audit_logs where entity_id=v_item and action='review_qb_standard_presentation'), 'No se registró auditoría');
      perform pg_temp.check_true(not exists(select 1 from public.qb_order_delivery_movements where order_id=v_order), 'Corrección creó movimiento');
    end if;

    perform pg_temp.check_true((select base_quantity=v_expected and requested_quantity=v_quantity and not physical_measurement_required from public.qb_order_items where id=v_item), 'Snapshot incorrecto');
    perform pg_temp.check_true((select stock_current=v_before_stock from public.products where id=v_product), 'Preparación descontó stock');
    select updated_at into strict v_stamp from public.qb_orders where id=v_order;
    v_confirm_key := gen_random_uuid()::text;
    perform public.confirm_qb_matrix_delivery(v_order,v_stamp,v_confirm_key);
    perform public.confirm_qb_matrix_delivery(v_order,v_stamp,v_confirm_key);
    perform pg_temp.check_true((select stock_current=v_before_stock-v_expected from public.products where id=v_product), 'Descuento incorrecto');
    perform pg_temp.check_true((select sum(c.quantity_consumed)=v_expected from public.inventory_lot_consumptions c
      join public.qb_order_delivery_movements m on m.id=c.delivery_movement_id where m.order_id=v_order), 'Consumo FIFO incorrecto');
    if v_case = 1 then
      perform public.reopen_qb_matrix_delivery(v_order,
        (select updated_at from public.qb_orders where id=v_order),
        'QA: verificar reversión de una caja',gen_random_uuid()::text);
      perform pg_temp.check_true((select stock_current=v_before_stock from public.products where id=v_product), 'Reversión no restauró stock');
      perform public.confirm_qb_matrix_delivery(v_order,
        (select updated_at from public.qb_orders where id=v_order),gen_random_uuid()::text);
      perform pg_temp.check_true((select stock_current=v_before_stock-v_expected from public.products where id=v_product), 'Reconfirmación duplicó descuento');
    end if;
    v_receipt := public.create_qb_receipt_line_draft(v_customer,array[v_order]);
    if v_case = 4 then
      v_rate := 58;
      select id into strict v_receipt_line from public.qb_receipt_lines where receipt_id=v_receipt;
      perform pg_temp.check_true((select line_total is null and base_price_used is null
        from public.qb_receipt_lines where id=v_receipt_line), 'La corrección tomó una tarifa sin aprobación');
      perform public.resolve_qb_receipt_presentation_tariff(v_receipt_line,v_rate,'Tarifa CAJA aprobada para fixture histórico');
    end if;
    perform pg_temp.check_true(exists(select 1 from public.qb_receipt_lines
      where receipt_id=v_receipt and commercial_quantity_snapshot=v_quantity
        and commercial_unit_label_snapshot='CAJA' and commercial_tariff_unit_snapshot='CAJA'
        and delivered_base_quantity=v_expected and base_price_used=v_rate and line_total=v_rate*v_quantity
        and cost_total_precise=v_expected*14), 'Recibo no conservó cantidad comercial, tarifa o FIFO');
  end loop;

  set local role authenticated;
  select updated_at into strict v_updated_at from public.qb_product_presentations where id=v_fixed;
  perform public.save_qb_product_presentation(v_product,v_fixed,v_updated_at,'Caja de tomate','CAJA',25,true,true,true,false);
  perform pg_temp.check_true(not exists(select 1 from public.qb_product_allowed_units where presentation_id=v_fixed and is_active), 'Presentación desactivada sigue habilitada');
  perform pg_temp.check_true((select count(*)=4 and bool_and(conversion_factor_to_base=22.5)
    from public.qb_order_items where product_presentation_id=v_fixed), 'Editar la presentación modificó snapshots existentes');
  perform set_config('request.jwt.claim.sub',v_inventory::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',v_inventory,'role','authenticated')::text,true);
  begin
    perform public.save_qb_product_presentation(v_product,null,null,'Fallo','FALLO',2,false,true,false,true);
    raise exception 'QA_INVENTORY_EDIT_ALLOWED';
  exception when insufficient_privilege then null;
  end;
  perform pg_temp.check_true(not exists(select 1 from public.qb_product_presentation_tariffs where presentation_id=v_fixed), 'Inventario puede leer tarifas');
  reset role;
end $$;

rollback;
