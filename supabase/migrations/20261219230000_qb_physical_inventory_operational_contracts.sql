begin;
-- Unpublished follow-up; no historical backfill.

CREATE OR REPLACE FUNCTION public.admin_update_qb_internal_order(p_order_id uuid, p_expected_updated_at timestamp with time zone, p_customer_notes text, p_operational_date date, p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_order public.qb_orders%rowtype;
  v_item jsonb;
  v_product record;
  v_allowed public.qb_product_allowed_units%rowtype;
  v_base_unit public.qb_units%rowtype;
  v_source_unit public.qb_units%rowtype;
  v_presentation public.qb_product_presentations%rowtype;
  v_comp record;
  v_product_id uuid;
  v_allowed_unit_id uuid;
  v_quantity numeric(18,6);
  v_factor numeric(18,9);
  v_validated jsonb := '[]'::jsonb;
  v_seen_products uuid[] := '{}';
  v_sort_order integer := 0;
  v_item_id uuid;
  v_snapshot_id uuid;
  v_old_snapshot_ids uuid[];
  v_position integer;
  v_current_date date := (now() at time zone 'America/La_Paz')::date;
  v_updated_at timestamptz;
begin
  select profile.role
  into v_role
  from public.profiles profile
  where profile.id = v_user_id
    and profile.is_active = true;

  if v_user_id is null or not coalesce(v_role in ('admin', 'administrador', 'supervisor'), false) then
    raise exception 'Solo administracion puede editar pedidos.';
  end if;

  if p_operational_date is null or p_operational_date < v_current_date then
    raise exception 'La fecha de entrega no puede ser anterior a hoy.';
  end if;
  if p_customer_notes is not null
    and length(trim(p_customer_notes)) > 1000 then
    raise exception 'Las notas generales superan el limite permitido.';
  end if;
  if p_items is null
    or jsonb_typeof(p_items) <> 'array'
    or jsonb_array_length(p_items) = 0
    or jsonb_array_length(p_items) > 30 then
    raise exception 'El pedido debe incluir entre 1 y 30 productos.';
  end if;

  select *
  into v_order
  from public.qb_orders orders
  where orders.id = p_order_id
  for update;

  if v_order.id is null then
    raise exception 'Pedido no encontrado.';
  end if;
  if v_role = 'supervisor' and exists (
    select 1 from public.qb_order_items i
    where i.order_id = v_order.id and i.order_input_mode = 'amount_bs'
  ) then
    raise exception 'Supervisor solo puede editar pedidos por cantidad.';
  end if;
  if v_order.updated_at is distinct from p_expected_updated_at then
    raise exception 'QB_ORDER_EDIT_CONFLICT';
  end if;
  if v_order.status <> 'pendiente_preparacion'
    or exists (
      select 1
      from public.qb_order_preparations preparation
      where preparation.order_id = v_order.id
    )
    or exists (
      select 1
      from public.qb_order_delivery_items delivery
      where delivery.order_id = v_order.id
    )
    or exists (
      select 1
      from public.qb_receipt_orders receipt_order
      where receipt_order.order_id = v_order.id
    ) then
    raise exception 'QB_ORDER_EDIT_STARTED';
  end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    begin
      v_product_id := (v_item ->> 'product_id')::uuid;
      v_allowed_unit_id := (v_item ->> 'allowed_unit_id')::uuid;
      v_quantity := (v_item ->> 'quantity')::numeric;
    exception when others then
      raise exception 'Uno de los productos tiene datos invalidos.';
    end;

    if v_quantity is null or v_quantity <= 0 or v_quantity > 10000
      or abs(v_quantity * 1000 - round(v_quantity * 1000)) > 0.000001
      or length(trim(coalesce(v_item ->> 'notes', ''))) > 500 then
      raise exception 'Uno de los productos tiene cantidad o notas invalidas.';
    end if;
    if v_product_id = any(v_seen_products) then
      raise exception 'No repitas productos en el mismo pedido.';
    end if;
    v_seen_products := array_append(v_seen_products, v_product_id);

    select
      product.id,
      coalesce(product.controls_actual_weight, false) as controls_actual_weight,
      coalesce((select a.physical_inventory_unit_id from public.qb_product_allowed_units a where a.id=v_allowed_unit_id and a.product_id=product.id and a.is_active),settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as base_unit_id
    into v_product
    from public.products product
    join public.qb_product_unit_settings settings
      on settings.product_id = product.id
    where product.id = v_product_id
      and product.is_active = true
      and coalesce(product.is_sellable, true) = true
      and coalesce(product.is_qb_loss_product, false) = false
      and settings.is_qb_active = true
      and settings.is_visible_in_qb_catalog = true;
    if not found then
      raise exception 'Uno de los productos ya no esta disponible.';
    end if;

    select *
    into v_allowed
    from public.qb_product_allowed_units allowed
    where allowed.id = v_allowed_unit_id
      and allowed.product_id = v_product.id
      and allowed.usage_context = 'pedido'
      and allowed.is_active = true;
    if not found
      or (coalesce(v_allowed.min_quantity, 0) > 0 and v_quantity < v_allowed.min_quantity)
      or (
        coalesce(v_allowed.quantity_step, 0) > 0
        and abs(((v_quantity - coalesce(v_allowed.min_quantity, v_allowed.quantity_step)) / v_allowed.quantity_step)
          - round((v_quantity - coalesce(v_allowed.min_quantity, v_allowed.quantity_step)) / v_allowed.quantity_step)) > 0.000001
      ) then
      raise exception 'La cantidad no coincide con la unidad seleccionada.';
    end if;

    select *
    into v_base_unit
    from public.qb_units unit
    where unit.id = v_product.base_unit_id
      and unit.is_active = true;
    if v_base_unit.id is null then
      raise exception 'La unidad base del producto no esta disponible.';
    end if;

    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      v_product.id,
      v_base_unit.id,
      coalesce((select d.code='peso' from public.qb_product_allowed_units a join public.qb_units u on u.id=a.physical_inventory_unit_id join public.qb_unit_dimensions d on d.id=u.dimension_id where a.id=v_allowed_unit_id and a.is_active),v_product.controls_actual_weight,false),
      v_allowed.unit_id,
      v_allowed.presentation_id
    );
    if not coalesce(v_comp.is_valid, false) then
      raise exception '%', coalesce(v_comp.error_message, 'La unidad seleccionada ya no esta disponible.');
    end if;

    if v_allowed.unit_id is not null then
      select * into v_source_unit
      from public.qb_units unit
      where unit.id = v_allowed.unit_id and unit.is_active = true;
      if not found then
        raise exception 'La unidad seleccionada ya no esta disponible.';
      end if;
      v_factor := v_comp.conversion_factor;
      v_validated := v_validated || jsonb_build_array(
        jsonb_build_object(
          'product_id', v_product.id,
          'allowed_unit_id', v_allowed.id,
          'source_kind', 'universal_unit',
          'source_unit_id', v_source_unit.id,
          'source_label', v_source_unit.symbol,
          'requested_quantity', v_quantity,
          'base_unit_id', v_base_unit.id,
          'base_unit_symbol', v_base_unit.symbol,
          'physical_measurement_required', v_comp.physical_measurement_required,
          'base_quantity', case when v_comp.physical_measurement_required then null else round(v_quantity * v_factor, 6) end,
          'factor', case when v_comp.physical_measurement_required then null else v_factor end,
          'notes', nullif(trim(coalesce(v_item ->> 'notes', '')), ''),
          'snapshot', jsonb_build_object('allowed_unit_id', v_allowed.id, 'unit_name', v_source_unit.name)
        )
      );
    else
      select * into v_presentation
      from public.qb_product_presentations presentation
      where presentation.id = v_allowed.presentation_id
        and presentation.product_id = v_product.id
        and presentation.is_active = true
        and presentation.allow_order = true;
      if not found then
        raise exception 'La presentacion seleccionada ya no esta disponible.';
      end if;
      v_factor := v_comp.conversion_factor;
      v_validated := v_validated || jsonb_build_array(
        jsonb_build_object(
          'product_id', v_product.id,
          'allowed_unit_id', v_allowed.id,
          'source_kind', 'product_presentation',
          'product_presentation_id', v_presentation.id,
          'source_label', v_presentation.symbol,
          'requested_quantity', v_quantity,
          'base_unit_id', v_base_unit.id,
          'base_unit_symbol', v_base_unit.symbol,
          'physical_measurement_required', false,
          'base_quantity', round(v_quantity * v_factor, 6),
          'factor', v_factor,
          'notes', nullif(trim(coalesce(v_item ->> 'notes', '')), ''),
          'snapshot', jsonb_build_object('allowed_unit_id', v_allowed.id, 'presentation_name', v_presentation.name)
        )
      );
    end if;
  end loop;

  select array_agg(item.conversion_snapshot_id)
  into v_old_snapshot_ids
  from public.qb_order_items item
  where item.order_id = v_order.id
    and item.conversion_snapshot_id is not null;

  delete from public.qb_order_items item
  where item.order_id = v_order.id;

  delete from public.qb_conversion_snapshots snapshot
  where snapshot.id = any(coalesce(v_old_snapshot_ids, array[]::uuid[]));

  v_sort_order := 0;
  for v_item in select value from jsonb_array_elements(v_validated)
  loop
    v_sort_order := v_sort_order + 1;
    insert into public.qb_order_items (
      order_id,
      product_id,
      allowed_unit_id,
      source_kind,
      source_unit_id,
      product_presentation_id,
      source_label,
      requested_quantity,
      base_unit_id,
      base_unit_symbol,
      base_quantity,
      conversion_factor_to_base,
      customer_notes,
      sort_order,
      physical_measurement_required
    )
    values (
      v_order.id,
      (v_item ->> 'product_id')::uuid,
      (v_item ->> 'allowed_unit_id')::uuid,
      v_item ->> 'source_kind',
      nullif(v_item ->> 'source_unit_id', '')::uuid,
      nullif(v_item ->> 'product_presentation_id', '')::uuid,
      v_item ->> 'source_label',
      (v_item ->> 'requested_quantity')::numeric,
      (v_item ->> 'base_unit_id')::uuid,
      v_item ->> 'base_unit_symbol',
      nullif(v_item ->> 'base_quantity', '')::numeric,
      nullif(v_item ->> 'factor', '')::numeric,
      nullif(v_item ->> 'notes', ''),
      v_sort_order,
      coalesce((v_item ->> 'physical_measurement_required')::boolean, false)
    )
    returning id into v_item_id;

    if not coalesce((v_item ->> 'physical_measurement_required')::boolean, false) then
      insert into public.qb_conversion_snapshots (
        source_table,
        source_id,
        product_id,
        dimension_code,
        source_kind,
        source_unit_id,
        product_presentation_id,
        source_label,
        source_quantity,
        base_unit_id,
        base_unit_symbol,
        base_quantity,
        conversion_factor_to_base,
        snapshot,
        created_by
      )
      values (
        'qb_order_items',
        v_item_id,
        (v_item ->> 'product_id')::uuid,
        'pedido',
        v_item ->> 'source_kind',
        nullif(v_item ->> 'source_unit_id', '')::uuid,
        nullif(v_item ->> 'product_presentation_id', '')::uuid,
        v_item ->> 'source_label',
        (v_item ->> 'requested_quantity')::numeric,
        (v_item ->> 'base_unit_id')::uuid,
        v_item ->> 'base_unit_symbol',
        (v_item ->> 'base_quantity')::numeric,
        (v_item ->> 'factor')::numeric,
        v_item -> 'snapshot',
        v_user_id
      )
      returning id into v_snapshot_id;

      update public.qb_order_items
      set conversion_snapshot_id = v_snapshot_id
      where id = v_item_id;
    end if;
  end loop;

  if v_order.operational_date is distinct from p_operational_date then
    perform pg_advisory_xact_lock(
      hashtextextended(
        'qb-operational-day:' || p_operational_date::text,
        0
      )
    );
    select coalesce(max(day_order.position), 0) + 1
    into v_position
    from public.qb_operational_day_orders day_order
    where day_order.operational_date = p_operational_date;

    update public.qb_operational_day_orders day_order
    set operational_date = p_operational_date,
        position = v_position,
        row_version = row_version + 1,
        updated_at = now()
    where day_order.order_id = v_order.id;
  end if;

  update public.qb_orders orders
  set operational_date = p_operational_date,
      customer_notes = nullif(trim(coalesce(p_customer_notes, '')), ''),
      updated_at = now()
  where orders.id = v_order.id
  returning orders.updated_at into v_updated_at;

  insert into public.audit_logs (
    user_id,
    action,
    entity_type,
    entity_id,
    metadata
  )
  values (
    v_user_id,
    'admin_update_qb_internal_order',
    'qb_order',
    v_order.id,
    jsonb_build_object(
      'reference', v_order.public_reference,
      'previous_operational_date', v_order.operational_date,
      'operational_date', p_operational_date,
      'item_count', jsonb_array_length(v_validated)
    )
  );

  return jsonb_build_object(
    'id', v_order.id,
    'updated_at', v_updated_at,
    'item_count', jsonb_array_length(v_validated)
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_update_qb_internal_order_after_preparation(p_order_id uuid, p_expected_updated_at timestamp with time zone, p_operational_date date, p_customer_notes text, p_reason text, p_items jsonb, p_idempotency_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_order public.qb_orders%rowtype;
  v_preparation public.qb_order_preparations%rowtype;
  v_saved public.qb_started_order_edit_requests%rowtype;
  v_input jsonb;
  v_current public.qb_order_items%rowtype;
  v_prep public.qb_order_preparation_items%rowtype;
  v_delivery public.qb_order_delivery_items%rowtype;
  v_product record;
  v_allowed public.qb_product_allowed_units%rowtype;
  v_source_unit public.qb_units%rowtype;
  v_base_unit public.qb_units%rowtype;
  v_presentation public.qb_product_presentations%rowtype;
  v_comp record;
  v_line_id uuid;
  v_product_id uuid;
  v_allowed_id uuid;
  v_quantity numeric(18,6);
  v_factor numeric(18,9);
  v_base_quantity numeric(18,6);
  v_pmr boolean;
  v_source_kind text;
  v_source_unit_id uuid;
  v_presentation_id uuid;
  v_source_label text;
  v_snapshot_id uuid;
  v_seen_products uuid[] := '{}';
  v_seen_items uuid[] := '{}';
  v_before jsonb;
  v_after jsonb;
  v_count integer := 0;
  v_updated_at timestamptz;
  v_request jsonb;
  v_response jsonb;
  v_current_date date := (now() at time zone 'America/La_Paz')::date;
begin
  perform set_config('qb.physical_order_edit','enabled',true);
  select profile.role into v_role
  from public.profiles profile
  where profile.id = v_user_id and profile.is_active = true;
  if v_user_id is null or not coalesce(v_role in ('admin','administrador'), false) then
    raise exception 'Solo administracion puede modificar pedidos.';
  end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) not between 8 and 200 then
    raise exception 'Clave de idempotencia invalida.';
  end if;
  if p_reason is null or length(trim(p_reason)) not between 3 and 500 then
    raise exception 'Indica un motivo de 3 a 500 caracteres.';
  end if;
  if p_customer_notes is not null and length(trim(p_customer_notes)) > 1000 then
    raise exception 'Las notas generales superan el limite permitido.';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
    or jsonb_array_length(p_items) not between 1 and 100 then
    raise exception 'El pedido debe conservar entre 1 y 100 productos.';
  end if;

  v_request := jsonb_build_object(
    'order_id',p_order_id,
    'expected_updated_at',p_expected_updated_at,'operational_date',p_operational_date,
    'customer_notes',nullif(trim(coalesce(p_customer_notes,'')),''),
    'reason',trim(p_reason),'items',p_items
  );
  insert into public.qb_started_order_edit_requests(idempotency_key,actor_id,request_payload)
  values(trim(p_idempotency_key),v_user_id,v_request) on conflict do nothing;
  select * into v_saved from public.qb_started_order_edit_requests
  where idempotency_key=trim(p_idempotency_key) for update;
  if v_saved.actor_id <> v_user_id or (
    v_saved.request_payload is distinct from v_request
    and not (
      not (v_saved.request_payload ? 'operational_date')
      and v_saved.request_payload = v_request - 'operational_date'
      and exists (select 1 from public.qb_orders o
        where o.id=p_order_id and o.operational_date=p_operational_date)
    )
  ) then
    raise exception 'QB_ORDER_EDIT_IDEMPOTENCY_CONFLICT';
  end if;
  if v_saved.response_payload is not null then
    return v_saved.response_payload || jsonb_build_object('replayed',true);
  end if;

  select * into v_order from public.qb_orders where id=p_order_id for update;
  if v_order.id is null then raise exception 'Pedido no encontrado.'; end if;
  if v_order.updated_at is distinct from p_expected_updated_at then
    raise exception 'QB_ORDER_EDIT_CONFLICT';
  end if;
  if v_order.delivered_at is not null or v_order.status in (
    'entregado_pendiente_recibo','incluido_en_recibo_borrador','recibo_emitido','cancelado'
  ) then
    raise exception 'QB_ORDER_ALREADY_DELIVERED';
  end if;
  if v_order.operational_date < v_current_date then
    raise exception 'No se puede modificar un pedido con fecha operativa pasada.';
  end if;
  if p_operational_date is distinct from v_order.operational_date then
    raise exception 'QB_ORDER_DATE_LOCKED_AFTER_PREPARATION';
  end if;
  select * into v_preparation from public.qb_order_preparations
  where order_id=p_order_id order by created_at desc limit 1 for update;
  if v_preparation.id is null or v_preparation.status='cancelado' then
    raise exception 'QB_ORDER_PREPARATION_NOT_ACTIVE';
  end if;

  -- First pass: validate every requested line before mutating
  for v_input in select value from jsonb_array_elements(p_items) loop
    begin
      v_line_id := nullif(v_input->>'order_item_id','')::uuid;
      v_product_id := (v_input->>'product_id')::uuid;
      v_allowed_id := (v_input->>'allowed_unit_id')::uuid;
      v_quantity := (v_input->>'quantity')::numeric;
    exception when others then
      raise exception 'Una linea tiene identificadores o cantidades invalidos.';
    end;
    if v_quantity is null or v_quantity <= 0 or v_quantity > 10000
      or abs(v_quantity*1000-round(v_quantity*1000)) > 0.000001
      or length(trim(coalesce(v_input->>'notes',''))) > 500 then
      raise exception 'Una linea tiene cantidad o notas invalidas.';
    end if;
    if v_product_id=any(v_seen_products) then raise exception 'No repitas productos en el pedido.'; end if;
    v_seen_products := array_append(v_seen_products,v_product_id);
    if v_line_id is not null then
      if v_line_id=any(v_seen_items) then raise exception 'Una linea se repite en el pedido.'; end if;
      v_seen_items := array_append(v_seen_items,v_line_id);
      select * into v_current from public.qb_order_items
      where id=v_line_id and order_id=p_order_id for update;
      if v_current.id is null then raise exception 'QB_ORDER_EDIT_CONFLICT'; end if;
      if v_current.row_version <> coalesce((v_input->>'expected_version')::integer,-1) then
        raise exception 'QB_ORDER_EDIT_CONFLICT';
      end if;
    else
      v_current := null;
    end if;

    select
      product.*,
      coalesce((select a.physical_inventory_unit_id from public.qb_product_allowed_units a where a.id=v_allowed_id and a.product_id=product.id and a.is_active),settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as resolved_base_unit_id
    into v_product
    from public.products product
    join public.qb_product_unit_settings settings on settings.product_id=product.id
    where product.id=v_product_id and product.is_active=true and coalesce(product.is_sellable,true)
      and not coalesce(product.is_qb_loss_product,false)
      and settings.is_qb_active and settings.is_visible_in_qb_catalog
    for share of product,settings;
    if v_product.id is null then raise exception 'Uno de los productos ya no esta disponible.'; end if;
    select * into v_allowed from public.qb_product_allowed_units unit
    where unit.id=v_allowed_id and unit.product_id=v_product_id and unit.usage_context='pedido'
      and unit.is_active for share;
    if v_allowed.id is null or (coalesce(v_allowed.min_quantity,0)>0 and v_quantity<v_allowed.min_quantity)
      or (coalesce(v_allowed.quantity_step,0)>0 and abs(
        ((v_quantity-coalesce(v_allowed.min_quantity,v_allowed.quantity_step))/v_allowed.quantity_step)
        - round((v_quantity-coalesce(v_allowed.min_quantity,v_allowed.quantity_step))/v_allowed.quantity_step)
      )>0.000001) then
      raise exception 'La cantidad no coincide con la unidad seleccionada.';
    end if;
    select * into v_base_unit from public.qb_units where id=v_product.resolved_base_unit_id and is_active for share;
    if v_base_unit.id is null then raise exception 'El producto no tiene unidad base activa.'; end if;

    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      v_product.id,
      v_base_unit.id,
      coalesce((select d.code='peso' from public.qb_product_allowed_units a join public.qb_units u on u.id=a.physical_inventory_unit_id join public.qb_unit_dimensions d on d.id=u.dimension_id where a.id=v_allowed_id and a.is_active),v_product.controls_actual_weight,false),
      v_allowed.unit_id,
      v_allowed.presentation_id
    );
    if not coalesce(v_comp.is_valid, false) then
      raise exception '%', coalesce(v_comp.error_message, 'La unidad seleccionada no tiene dimension compatible.');
    end if;

    if v_line_id is not null and exists (
      select 1 from public.qb_order_delivery_items delivery
      where delivery.order_item_id=v_line_id and delivery.delivered_base_quantity>0
    ) and (v_current.product_id<>v_product_id or v_current.allowed_unit_id<>v_allowed_id
      or v_current.requested_quantity<>v_quantity) then
      raise exception 'QB_ORDER_LINE_ALREADY_DELIVERED';
    end if;
  end loop;

  -- Remove omitted, not-yet-delivered lines
  for v_current in select * from public.qb_order_items where order_id=p_order_id order by id for update loop
    if not (v_current.id=any(v_seen_items)) then
      if exists(select 1 from public.qb_order_delivery_items d where d.order_item_id=v_current.id and d.delivered_base_quantity>0)
        or exists(select 1 from public.qb_receipt_lines r where r.order_id=p_order_id and r.preparation_item_id in
          (select p.id from public.qb_order_preparation_items p where p.order_item_id=v_current.id)) then
        raise exception 'QB_ORDER_LINE_ALREADY_DELIVERED';
      end if;
      select * into v_prep from public.qb_order_preparation_items where order_item_id=v_current.id for update;
      select * into v_delivery from public.qb_order_delivery_items where order_item_id=v_current.id for update;
      if v_delivery.id is not null and (
        v_delivery.delivered_base_quantity>0
        or exists(select 1 from public.qb_order_delivery_movements m where m.delivery_item_id=v_delivery.id)
        or exists(select 1 from public.qb_same_day_reconciliation_requests r where r.delivery_item_id=v_delivery.id)
      ) then raise exception 'QB_ORDER_LINE_ALREADY_DELIVERED'; end if;
      v_before := jsonb_build_object('order_item',to_jsonb(v_current),
        'preparation_item',case when v_prep.id is null then null else to_jsonb(v_prep) end,
        'delivery_item',case when v_delivery.id is null then null else to_jsonb(v_delivery) end);
      insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
      values(v_user_id,'admin_remove_qb_order_line','qb_order_item',v_current.id,
        jsonb_build_object('reason',trim(p_reason),'before',v_before,'order_id',p_order_id));
      if v_delivery.id is not null then delete from public.qb_order_delivery_items where id=v_delivery.id; end if;
      if v_prep.id is not null then delete from public.qb_order_preparation_items where id=v_prep.id; end if;
      delete from public.qb_order_items where id=v_current.id;
      v_count := v_count+1;
    end if;
  end loop;

  -- Apply retained and newly added lines
  for v_input in select value from jsonb_array_elements(p_items) loop
    v_line_id := nullif(v_input->>'order_item_id','')::uuid;
    v_product_id := (v_input->>'product_id')::uuid;
    v_allowed_id := (v_input->>'allowed_unit_id')::uuid;
    v_quantity := (v_input->>'quantity')::numeric;
    select
      product.*,
      coalesce((select a.physical_inventory_unit_id from public.qb_product_allowed_units a where a.id=v_allowed_id and a.product_id=product.id and a.is_active),settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as resolved_base_unit_id
    into v_product
    from public.products product
    join public.qb_product_unit_settings settings on settings.product_id=product.id
    where product.id=v_product_id;
    select * into v_base_unit from public.qb_units where id=v_product.resolved_base_unit_id;
    select * into v_allowed from public.qb_product_allowed_units where id=v_allowed_id;
    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      v_product.id,
      v_base_unit.id,
      coalesce((select d.code='peso' from public.qb_product_allowed_units a join public.qb_units u on u.id=a.physical_inventory_unit_id join public.qb_unit_dimensions d on d.id=u.dimension_id where a.id=v_allowed_id and a.is_active),v_product.controls_actual_weight,false),
      v_allowed.unit_id,
      v_allowed.presentation_id
    );
    v_pmr := coalesce(v_comp.physical_measurement_required, false);
    if v_allowed.unit_id is not null then
      select * into v_source_unit from public.qb_units where id=v_allowed.unit_id;
      v_source_kind:='universal_unit'; v_source_label:=v_source_unit.symbol; v_source_unit_id:=v_source_unit.id;
      v_presentation_id:=null;
    else
      select * into v_presentation from public.qb_product_presentations where id=v_allowed.presentation_id;
      v_source_kind:='product_presentation'; v_source_label:=v_presentation.symbol; v_presentation_id:=v_presentation.id;
      v_source_unit_id:=null;
    end if;
    v_factor := case when v_pmr then null else v_comp.conversion_factor end;
    v_base_quantity := case when v_pmr then null else round(v_quantity * v_factor, 6) end;

    if v_line_id is null then
      insert into public.qb_order_items(order_id,product_id,allowed_unit_id,source_kind,source_unit_id,
        product_presentation_id,source_label,requested_quantity,base_unit_id,base_unit_symbol,base_quantity,
        conversion_factor_to_base,customer_notes,sort_order,physical_measurement_required)
      values(p_order_id,v_product_id,v_allowed_id,v_source_kind,v_source_unit_id,v_presentation_id,v_source_label,
        v_quantity,v_base_unit.id,v_base_unit.symbol,v_base_quantity,v_factor,
        nullif(trim(coalesce(v_input->>'notes','')),''),coalesce((select max(sort_order)+1 from public.qb_order_items where order_id=p_order_id),1),
        v_pmr)
      returning id into v_line_id;
      if not v_pmr then
        insert into public.qb_conversion_snapshots(source_table,source_id,product_id,dimension_code,source_kind,
          source_unit_id,product_presentation_id,source_label,source_quantity,base_unit_id,base_unit_symbol,
          base_quantity,conversion_factor_to_base,snapshot,created_by)
        values('qb_order_items',v_line_id,v_product_id,'pedido',v_source_kind,v_source_unit_id,v_presentation_id,
          v_source_label,v_quantity,v_base_unit.id,v_base_unit.symbol,v_base_quantity,v_factor,
          jsonb_build_object('allowed_unit_id',v_allowed_id,'source_label',v_source_label,'reason',trim(p_reason)),v_user_id)
        returning id into v_snapshot_id;
        update public.qb_order_items set conversion_snapshot_id=v_snapshot_id where id=v_line_id;
      end if;
      insert into public.qb_order_preparation_items(preparation_id,order_item_id,product_id,requested_source_label,
        requested_quantity,requested_base_unit_id,requested_base_unit_symbol,requested_base_quantity,actual_quantity,
        actual_base_quantity,status,preparation_check,display_unit_id,physical_measurement_required)
      values(v_preparation.id,v_line_id,v_product_id,v_source_label,v_quantity,v_base_unit.id,v_base_unit.symbol,
        v_base_quantity,0,case when v_pmr then null else 0 end,'no_disponible',false,'original',v_pmr);
      insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
      values(v_user_id,'admin_add_qb_order_line','qb_order_item',v_line_id,
        jsonb_build_object('reason',trim(p_reason),'after',jsonb_build_object('product_id',v_product_id,
        'quantity',v_quantity,'unit',v_source_label,'base_quantity',v_base_quantity,'physical_measurement_required',v_pmr),'order_id',p_order_id));
      v_count:=v_count+1;
    else
      select * into v_current from public.qb_order_items where id=v_line_id and order_id=p_order_id for update;
      select * into v_prep from public.qb_order_preparation_items where order_item_id=v_line_id for update;
      select * into v_delivery from public.qb_order_delivery_items where order_item_id=v_line_id for update;
      v_before:=jsonb_build_object('order_item',to_jsonb(v_current),
        'preparation_item',case when v_prep.id is null then null else to_jsonb(v_prep) end,
        'delivery_item',case when v_delivery.id is null then null else to_jsonb(v_delivery) end);
      if v_current.product_id<>v_product_id or v_current.allowed_unit_id<>v_allowed_id or v_current.requested_quantity<>v_quantity then
        if exists(select 1 from public.qb_order_delivery_items d where d.order_item_id=v_line_id and d.delivered_base_quantity>0)
          or exists(select 1 from public.qb_order_delivery_movements m where m.delivery_item_id=v_delivery.id)
          or exists(select 1 from public.qb_same_day_reconciliation_requests r where r.delivery_item_id=v_delivery.id)
          or exists(select 1 from public.qb_receipt_lines r where r.order_id=p_order_id and r.preparation_item_id=v_prep.id) then
          raise exception 'QB_ORDER_LINE_ALREADY_DELIVERED';
        end if;
        v_snapshot_id := null;
        if not v_pmr then
          insert into public.qb_conversion_snapshots(source_table,source_id,product_id,dimension_code,source_kind,
            source_unit_id,product_presentation_id,source_label,source_quantity,base_unit_id,base_unit_symbol,
            base_quantity,conversion_factor_to_base,snapshot,created_by)
          values('qb_order_items',v_line_id,v_product_id,'pedido',v_source_kind,v_source_unit_id,v_presentation_id,
            v_source_label,v_quantity,v_base_unit.id,v_base_unit.symbol,v_base_quantity,
            v_factor,jsonb_build_object('allowed_unit_id',v_allowed_id,'reason',trim(p_reason)),v_user_id)
          returning id into v_snapshot_id;
        end if;
        update public.qb_order_items set product_id=v_product_id,allowed_unit_id=v_allowed_id,source_kind=v_source_kind,
          source_unit_id=v_source_unit_id,product_presentation_id=v_presentation_id,source_label=v_source_label,
          requested_quantity=v_quantity,base_unit_id=v_base_unit.id,base_unit_symbol=v_base_unit.symbol,
          base_quantity=v_base_quantity,conversion_factor_to_base=v_factor,conversion_snapshot_id=v_snapshot_id,
          physical_measurement_required=v_pmr,
          customer_notes=nullif(trim(coalesce(v_input->>'notes','')),''),row_version=row_version+1,updated_at=now()
        where id=v_line_id;
        if v_prep.id is not null then
          update public.qb_order_preparation_items set
            product_id=v_product_id,
            requested_source_label=v_source_label,
            requested_quantity=v_quantity,
            requested_base_unit_id=v_base_unit.id,
            requested_base_unit_symbol=v_base_unit.symbol,
            requested_base_quantity=v_base_quantity,
            physical_measurement_required=v_pmr,
            actual_quantity=0,
            actual_base_quantity=case when v_pmr then null else 0 end,
            actual_allowed_unit_id=null,
            actual_source_kind=null,
            actual_source_unit_id=null,
            actual_product_presentation_id=null,
            actual_source_label=null,
            actual_base_unit_id=null,
            actual_base_unit_symbol=null,
            conversion_factor_to_base=null,
            conversion_snapshot_id=null,
            actual_weight_kg=case when v_pmr then null else actual_weight_kg end,
            actual_weight_value=case when v_pmr then null else actual_weight_value end,
            actual_weight_unit_id=case when v_pmr then null else actual_weight_unit_id end,
            actual_weight_factor_to_kg=case when v_pmr then null else actual_weight_factor_to_kg end,
            preparation_check=false,
            status='no_disponible',
            origin_plan_confirmed=false,
            planned_pending_base_quantity=0,
            planned_external_base_quantity=0,
            planned_review_base_quantity=0,
            row_version=row_version+1,
            updated_at=now()
          where id=v_prep.id;
        end if;
        if v_delivery.id is not null then
          update public.qb_order_delivery_items set
            product_id=v_product_id,source_label=v_source_label,base_unit_id=v_base_unit.id,
            base_unit_symbol=v_base_unit.symbol,conversion_factor_to_base=v_factor,
            physical_measurement_required=v_pmr,
            prepared_quantity_snapshot=0,
            prepared_base_quantity_snapshot=0,
            externally_sourced_quantity=0,externally_sourced_base_quantity=0,
            delivered_quantity=0,delivered_base_quantity=0,delivery_check=false,
            source_origin_confirmed=false,warehouse_used_base_quantity=0,
            pending_incoming_base_quantity=0,external_definitive_base_quantity=0,
            origin_review_base_quantity=0,row_version=row_version+1,
            last_idempotency_key=null,updated_at=now()
          where id=v_delivery.id;
        end if;
        v_after:=jsonb_build_object('order_item',to_jsonb((select i from public.qb_order_items i where i.id=v_line_id)),
          'preparation_item',case when v_prep.id is null then null else to_jsonb((select p from public.qb_order_preparation_items p where p.id=v_prep.id)) end,
          'delivery_item',case when v_delivery.id is null then null else to_jsonb((select d from public.qb_order_delivery_items d where d.id=v_delivery.id)) end);
        insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
        values(v_user_id,'admin_update_qb_order_line_after_preparation','qb_order_item',v_line_id,
          jsonb_build_object('reason',trim(p_reason),'before',v_before,'after',v_after,'order_id',p_order_id,
          'physical_measurement_preserved',v_prep.id is not null));
        v_count:=v_count+1;
      elsif v_current.customer_notes is distinct from nullif(trim(coalesce(v_input->>'notes','')),'') then
        update public.qb_order_items set customer_notes=nullif(trim(coalesce(v_input->>'notes','')),''),
          row_version=row_version+1,updated_at=now() where id=v_line_id;
        insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
        values(v_user_id,'admin_update_qb_order_line_note','qb_order_item',v_line_id,
          jsonb_build_object('reason',trim(p_reason),'before',v_current.customer_notes,
          'after',nullif(trim(coalesce(v_input->>'notes','')),''),'order_id',p_order_id));
        v_count:=v_count+1;
      end if;
    end if;
  end loop;

  update public.qb_orders set customer_notes=nullif(trim(coalesce(p_customer_notes,'')),''),updated_at=now()
  where id=p_order_id returning updated_at into v_updated_at;
  insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
  values(v_user_id,'admin_update_qb_order_after_preparation','qb_order',p_order_id,
    jsonb_build_object('reason',trim(p_reason),'before',jsonb_build_object('customer_notes',v_order.customer_notes),
      'after',jsonb_build_object('customer_notes',nullif(trim(coalesce(p_customer_notes,'')),'')),
      'line_changes',v_count,'preparation_id',v_preparation.id));
  v_response:=jsonb_build_object('id',p_order_id,'updated_at',v_updated_at,'changed_lines',v_count,'replayed',false);
  update public.qb_started_order_edit_requests set response_payload=v_response
  where idempotency_key=trim(p_idempotency_key);
  perform set_config('qb.physical_order_edit','',true);
  return v_response;
end;
$function$;

CREATE OR REPLACE FUNCTION private.capture_qb_order_physical_basis()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare basis uuid;
begin
 select physical_inventory_unit_id into basis from public.qb_product_allowed_units where id=new.allowed_unit_id and product_id=new.product_id and is_active;
 if basis is not null then
  if basis<>new.base_unit_id then raise exception 'La unidad física del pedido no coincide con su opción.';end if;
  new.physical_inventory_unit_id:=basis;
 elsif tg_op='UPDATE' and old.physical_inventory_unit_id is not null then
 if current_setting('qb.physical_order_edit',true) is distinct from 'enabled' or exists(select 1 from public.qb_order_preparation_items p join public.qb_order_delivery_movements m on m.preparation_item_id=p.id where p.order_item_id=old.id) then raise exception 'La base física requiere edición auditada sin entregas confirmadas.';end if;
 new.physical_inventory_unit_id:=null;
 end if;
 return new;
end $function$;

CREATE OR REPLACE FUNCTION public.confirm_qb_matrix_delivery_finalization_v1(p_order_id uuid, p_expected_updated_at timestamp with time zone, p_idempotency_key text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_user uuid := auth.uid();
  v_role text;
  v_order public.qb_orders%rowtype;
  v_preparation public.qb_order_preparations%rowtype;
  v_confirmation public.qb_order_delivery_confirmations%rowtype;
  v_line record;
  v_before numeric(18,6);
  v_after numeric(18,6);
  v_inventory_movement uuid;
  v_delivery_movement uuid;
  v_request public.qb_same_day_reconciliation_requests%rowtype;
  v_day date;
  v_source_class text;
  v_source_key text;
  v_warehouse numeric(18,6);
  v_pending numeric(18,6);
  v_external numeric(18,6);
  v_declared numeric(18,6);
  v_prepared_cap numeric(18,6);
  v_delivery_version integer;
begin
  select role into v_role from public.profiles where id=v_user and is_active;
  if v_user is null or not coalesce(v_role in ('admin','administrador','entregador'),false) then
    raise exception 'Solo administración o entrega puede confirmar la entrega.' using errcode='42501';
  end if;
  if length(trim(coalesce(p_idempotency_key,''))) not between 8 and 200 then
    raise exception 'La clave de idempotencia de entrega no es válida.' using errcode='22023';
  end if;
  select * into v_order from public.qb_orders where id=p_order_id for update;
  if v_order.id is null or v_order.updated_at is distinct from p_expected_updated_at then
    raise exception 'QB_MATRIX_CONFLICT: el pedido cambió en otro dispositivo.' using errcode='40001';
  end if;
  if v_order.status<>'preparado' then raise exception 'El pedido debe estar preparado.'; end if;
  select * into v_preparation from public.qb_order_preparations
   where order_id=p_order_id and status='preparado' for update;
  if v_preparation.id is null then raise exception 'Preparación finalizada no encontrada.'; end if;
  select * into v_confirmation from public.qb_order_delivery_confirmations
   where order_id=p_order_id for update;
  if v_confirmation.id is null then
    v_delivery_version:=1;
  elsif v_confirmation.status='reabierto' then
    v_delivery_version:=v_confirmation.confirmation_version+1;
  else
    raise exception 'La entrega ya está confirmada.';
  end if;
  if exists (
    select 1 from public.qb_order_items oi
    left join public.qb_order_delivery_items di on di.order_item_id=oi.id
    where oi.order_id=p_order_id and oi.physical_measurement_required
      and (di.id is null or di.actual_weight_kg is null or di.actual_weight_kg<=0)
  ) then raise exception 'Registra un peso físico válido antes de confirmar la entrega.'; end if;
  if exists (
    select 1 from public.qb_order_items oi left join public.qb_order_delivery_items di on di.order_item_id=oi.id
     where oi.order_id=p_order_id and (di.id is null or not di.delivery_check or (not oi.physical_measurement_required and coalesce(oi.conversion_factor_to_base,0)<=0)
      or (oi.physical_measurement_required and (di.actual_weight_kg is null or di.actual_weight_kg<=0 or di.delivered_base_quantity<=0)))
  ) then raise exception 'Revisa la cantidad real y marca cada producto antes de confirmar.'; end if;
  perform p.id from public.products p
   where p.id in (select product_id from public.qb_order_delivery_items where order_id=p_order_id)
   order by p.id for update;

  for v_line in
    select di.*,prep.preparation_id,oi.base_unit_symbol as requested_base_unit_symbol,oi.physical_measurement_required,oi.physical_inventory_unit_id
      from public.qb_order_delivery_items di
      join public.qb_order_preparation_items prep on prep.id=di.preparation_item_id
      join public.qb_order_items oi on oi.id=di.order_item_id
     where di.order_id=p_order_id order by di.product_id,di.id
  loop
    if not coalesce(v_line.source_origin_confirmed,false) and coalesce(v_line.prepared_quantity_snapshot,0)<=0 then raise exception 'Revisa la entrega física y confirma el origen real antes de confirmar.';end if;
    if exists (select 1 from public.qb_order_delivery_movements dm
        where dm.preparation_item_id=v_line.preparation_item_id and dm.confirmation_version=v_delivery_version) then
      raise exception 'Ya existe un movimiento para este ciclo de entrega; actualiza la Tabla antes de confirmar.';
    end if;
    select stock_current into v_before from public.products
     where id=v_line.product_id and is_active and not coalesce(is_qb_loss_product,false);
    if v_line.physical_inventory_unit_id is not null then perform pg_advisory_xact_lock(hashtextextended(v_line.product_id::text||':'||v_line.physical_inventory_unit_id::text,0));v_before:=private.qb_physical_stock(v_line.product_id,v_line.physical_inventory_unit_id);end if;
    if v_before is null then raise exception 'Producto de entrega no disponible.'; end if;
    v_declared:=case when v_line.source_origin_confirmed then greatest(coalesce(v_line.warehouse_used_base_quantity,0),0) else v_line.delivered_base_quantity end;
    v_prepared_cap:=case when v_line.physical_measurement_required then coalesce(v_line.prepared_base_quantity_snapshot,0)
      when v_line.delivered_quantity>0 then v_line.delivered_base_quantity*least(1,coalesce(v_line.prepared_quantity_snapshot,0)/v_line.delivered_quantity) else 0 end;
    v_warehouse:=least(greatest(v_before,0),round(least(v_line.delivered_base_quantity,v_declared,v_prepared_cap),case when v_line.physical_inventory_unit_id is null then 3 else 6 end));
    v_external:=greatest(coalesce(v_line.external_definitive_base_quantity,0),0);
    v_pending:=greatest(round(v_line.delivered_base_quantity,case when v_line.physical_inventory_unit_id is null then 3 else 6 end)-v_warehouse-v_external,0);
    update public.qb_order_delivery_items set
      warehouse_used_base_quantity=v_warehouse,
      pending_incoming_base_quantity=v_pending,
      external_definitive_base_quantity=v_external,
      origin_review_base_quantity=0,
      externally_sourced_base_quantity=v_pending+v_external,
      externally_sourced_quantity=case when v_line.physical_measurement_required then 0 else round((v_pending+v_external)/v_line.conversion_factor_to_base,6) end,
      source_origin_confirmed=true
     where id=v_line.id;
    v_inventory_movement:=null;
    if v_warehouse>0 then
      v_after:=v_before-v_warehouse;
      insert into public.inventory_movements(product_id,movement_type,quantity,stock_before,stock_after,reason,notes,created_by,physical_inventory_unit_id)
      values(v_line.product_id,'salida',v_warehouse,v_before,v_after,'Entrega QB',
        'Componente confirmado desde almacén; pedido '||p_order_id::text||'; ciclo '||v_delivery_version::text,v_user,v_line.physical_inventory_unit_id)
      returning id into v_inventory_movement;
      if v_line.physical_inventory_unit_id is null then update public.products set stock_current=v_after where id=v_line.product_id;end if;
    end if;
    insert into public.qb_order_delivery_movements(
      order_id,preparation_id,preparation_item_id,product_id,inventory_movement_id,
      delivered_base_quantity,warehouse_base_quantity,delivery_item_id,delivered_by,delivered_at,confirmation_version
    ) values(
      p_order_id,v_line.preparation_id,v_line.preparation_item_id,v_line.product_id,v_inventory_movement,
      v_line.delivered_base_quantity,v_warehouse,v_line.id,v_user,now(),v_delivery_version
    ) returning id into v_delivery_movement;

    if v_pending>0 or v_line.external_definitive_base_quantity>0 then
      v_day:=(now() at time zone 'America/La_Paz')::date;
      v_source_class:=case when v_pending>0 then 'pending' else 'external_definitive' end;
      v_source_key:='delivery-origin-'||v_delivery_movement::text;
      insert into public.qb_same_day_reconciliation_requests(
        delivery_movement_id,delivery_item_id,order_id,product_id,operational_date,
        delivered_base_quantity,warehouse_base_quantity,externally_sourced_base_quantity,
        pending_quantity,reconciled_quantity,classification,status,classification_note,idempotency_key,classified_by
      ) values(
        v_delivery_movement,v_line.id,p_order_id,v_line.product_id,v_day,
        v_line.delivered_base_quantity,v_warehouse,v_pending+v_external,v_pending,0,
        v_source_class,v_source_class,'Origen registrado al confirmar la entrega.',v_source_key,v_user
      ) returning * into v_request;
      insert into public.qb_same_day_reconciliation_events(request_id,classification,pending_quantity,note,idempotency_key,actor_id)
      values(v_request.id,v_source_class,v_pending,'Origen registrado al confirmar la entrega.',v_source_key||'-event',v_user);
    end if;
  end loop;

  insert into public.qb_order_delivery_confirmations(
    order_id,status,confirmation_version,idempotency_key,confirmed_by,confirmed_at
  ) values(p_order_id,'confirmado',v_delivery_version,p_idempotency_key,v_user,now())
  on conflict(order_id) do update set status='confirmado',
    confirmation_version=excluded.confirmation_version,idempotency_key=excluded.idempotency_key,
    confirmed_by=excluded.confirmed_by,confirmed_at=excluded.confirmed_at;
  update public.qb_orders set status='entregado_pendiente_recibo',delivered_by=v_user,delivered_at=now()
   where id=p_order_id;
  insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
  values(v_user,'confirm_qb_matrix_delivery','qb_order',p_order_id,
    jsonb_build_object('idempotency_key',p_idempotency_key,'source_distribution','automatic',
      'confirmation_version',v_delivery_version));
  return p_order_id;
end;
$function$;

CREATE OR REPLACE FUNCTION private.consume_qb_physical_fifo(p_delivery uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare delivery public.qb_order_delivery_movements%rowtype; movement public.inventory_movements%rowtype; remaining numeric; take numeric; lot record;
begin
 select * into strict delivery from public.qb_order_delivery_movements where id=p_delivery;
 select * into strict movement from public.inventory_movements where id=delivery.inventory_movement_id;
 if movement.physical_inventory_unit_id is null or movement.product_id<>delivery.product_id or movement.movement_type<>'salida' or movement.quantity<>delivery.warehouse_base_quantity then raise exception 'Salida física inconsistente.';end if;
 insert into public.inventory_fifo_consumption_runs(inventory_movement_id) values(movement.id) on conflict do nothing;
 if not found then return;end if;
 remaining:=movement.quantity;
 for lot in select * from public.inventory_lots where product_id=movement.product_id and physical_inventory_unit_id=movement.physical_inventory_unit_id and remaining_quantity>0 order by received_at,created_at,id for update loop
  exit when remaining<=0;take:=least(remaining,lot.remaining_quantity);
  update public.inventory_lots set remaining_quantity=remaining_quantity-take where id=lot.id;
  insert into public.inventory_lot_consumptions(lot_id,product_id,delivery_movement_id,inventory_movement_id,quantity_consumed,unit_cost,total_cost,cost_status,physical_inventory_unit_id)
  values(lot.id,lot.product_id,p_delivery,movement.id,take,lot.unit_cost,round(take*lot.unit_cost,8),case when lot.unit_cost is null then 'historical_unknown' else 'known' end,movement.physical_inventory_unit_id);
  remaining:=remaining-take;
 end loop;
 if remaining>0 then raise exception 'Stock físico insuficiente; no se consumen lotes de otra unidad.';end if;
end $function$;
CREATE OR REPLACE FUNCTION private.consume_inventory_fifo_for_reconciliation(p_delivery_movement_id uuid, p_inventory_movement_id uuid, p_product_id uuid, p_quantity numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_remaining numeric(18, 6) := p_quantity;
  v_take numeric(18, 6);
  v_stock_before numeric(18, 6);
  v_movement_quantity numeric(18, 6);
  v_lot_total numeric(18, 6);
  v_gap numeric(18, 6);
  v_lot record;
  v_basis uuid;
begin
  select movement.stock_before, movement.quantity
    into v_stock_before, v_movement_quantity
    from public.inventory_movements movement
   where movement.id = p_inventory_movement_id
     and movement.product_id = p_product_id
     and movement.movement_type = 'salida';
  if v_stock_before is null or v_movement_quantity <> p_quantity then
    raise exception 'La salida de conciliación no coincide con su cantidad.';
  end if;

  insert into public.inventory_fifo_consumption_runs(inventory_movement_id)
  values (p_inventory_movement_id) on conflict do nothing;
  if not found then return; end if;

  select physical_inventory_unit_id into v_basis from public.inventory_movements where id=p_inventory_movement_id;
  if v_basis is not null then
    for v_lot in select * from public.inventory_lots where product_id=p_product_id and physical_inventory_unit_id=v_basis and remaining_quantity>0 order by received_at,created_at,id for update loop
      exit when v_remaining<=0;v_take:=least(v_remaining,v_lot.remaining_quantity);
      update public.inventory_lots set remaining_quantity=remaining_quantity-v_take where id=v_lot.id;
      insert into public.inventory_lot_consumptions(lot_id,product_id,delivery_movement_id,inventory_movement_id,quantity_consumed,unit_cost,total_cost,cost_status,physical_inventory_unit_id)
      values(v_lot.id,p_product_id,p_delivery_movement_id,p_inventory_movement_id,v_take,v_lot.unit_cost,round(v_take*v_lot.unit_cost,8),case when v_lot.unit_cost is null then 'historical_unknown' else 'known' end,v_basis);
      v_remaining:=v_remaining-v_take;
    end loop;
    if v_remaining>0 then raise exception 'FIFO insuficiente en la base física de conciliación.';end if;
    return;
  end if;
  select coalesce(sum(remaining_quantity), 0) into v_lot_total
    from public.inventory_lots where physical_inventory_unit_id is null and product_id = p_product_id;
  v_gap := greatest(v_lot_total - greatest(v_stock_before, 0), 0);
  if v_gap > 0 then
    for v_lot in
      select id, remaining_quantity, unit_cost from public.inventory_lots
       where physical_inventory_unit_id is null and product_id = p_product_id and remaining_quantity > 0
       order by received_at, created_at, id for update
    loop
      exit when v_gap <= 0;
      v_take := least(v_gap, v_lot.remaining_quantity);
      update public.inventory_lots set remaining_quantity = remaining_quantity - v_take where id = v_lot.id;
      insert into public.inventory_lot_writeoffs(lot_id, detected_delivery_movement_id, quantity, unit_cost)
      values (v_lot.id, p_delivery_movement_id, v_take, v_lot.unit_cost);
      v_gap := v_gap - v_take;
    end loop;
  end if;

  select coalesce(sum(remaining_quantity), 0) into v_lot_total
    from public.inventory_lots where physical_inventory_unit_id is null and product_id = p_product_id;
  v_take := least(v_remaining, greatest(v_stock_before - v_lot_total, 0));
  if v_take > 0 then
    insert into public.inventory_lot_consumptions(
      lot_id, product_id, delivery_movement_id, inventory_movement_id, quantity_consumed, unit_cost, total_cost, cost_status
    ) values (null, p_product_id, p_delivery_movement_id, p_inventory_movement_id, v_take, null, null, 'historical_unknown');
    v_remaining := v_remaining - v_take;
  end if;

  for v_lot in
    select id, remaining_quantity, unit_cost from public.inventory_lots
     where physical_inventory_unit_id is null and product_id = p_product_id and remaining_quantity > 0
     order by received_at, created_at, id for update
  loop
    exit when v_remaining <= 0;
    v_take := least(v_remaining, v_lot.remaining_quantity);
    update public.inventory_lots set remaining_quantity = remaining_quantity - v_take where id = v_lot.id;
    insert into public.inventory_lot_consumptions(
      lot_id, product_id, delivery_movement_id, inventory_movement_id, quantity_consumed, unit_cost, total_cost, cost_status
    ) values (
      v_lot.id, p_product_id, p_delivery_movement_id, p_inventory_movement_id, v_take, v_lot.unit_cost,
      case when v_lot.unit_cost is null or v_lot.unit_cost <= 0 then null else round(v_take * v_lot.unit_cost, 8) end,
      case when v_lot.unit_cost is null or v_lot.unit_cost <= 0 then 'historical_unknown' else 'known' end
    );
    v_remaining := v_remaining - v_take;
  end loop;
  if v_remaining > 0 then
    insert into public.inventory_lot_consumptions(
      lot_id, product_id, delivery_movement_id, inventory_movement_id, quantity_consumed, unit_cost, total_cost, cost_status
    ) values (null, p_product_id, p_delivery_movement_id, p_inventory_movement_id, v_remaining, null, null, 'historical_unknown');
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION private.reconcile_qb_same_day_pending_for_product(p_product_id uuid, p_operational_date date, p_receipt_id uuid DEFAULT NULL::uuid, p_actor_id uuid DEFAULT NULL::uuid)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_stock numeric(18,6);
  v_source record;
  v_request public.qb_same_day_reconciliation_requests%rowtype;
  v_available numeric(18,6);
  v_amount numeric(18,6);
  v_after numeric(18,6);
  v_inventory_movement_id uuid;
  v_allocation_total numeric(18,6) := 0;
begin
  select stock_current into v_stock from public.products
   where id = p_product_id and is_active and coalesce(is_qb_loss_product,false) = false for update;
  if v_stock is null then raise exception 'Producto no disponible para conciliación.'; end if;
  for v_source in
    select receipt_movement.id as source_id,
           lot.id as lot_id,lot.physical_inventory_unit_id as basis,
           greatest(least(lot.remaining_quantity, lot.initial_quantity - coalesce(allocated.quantity,0)),0) as available
      from public.qb_merchandise_receipt_movements receipt_movement
      join public.qb_merchandise_receipts receipt on receipt.id = receipt_movement.receipt_id
      join public.inventory_lots lot on lot.source_receipt_movement_id = receipt_movement.id
      left join lateral (
        select sum(allocation.quantity) as quantity from public.qb_same_day_reconciliation_allocations allocation
         where allocation.source_receipt_movement_id = receipt_movement.id
      ) allocated on true
     where receipt.status = 'confirmado'
       and (receipt.confirmed_at at time zone 'America/La_Paz')::date = p_operational_date
       and (p_receipt_id is null or receipt.id = p_receipt_id)
       and receipt_movement.product_id = p_product_id
       and receipt_movement.movement_type = 'entrada'
       and receipt_movement.movement_role in ('direct_entry','classified_output')
       and receipt_movement.inventory_movement_id is not null
     order by receipt.confirmed_at,lot.received_at,lot.created_at,receipt_movement.id
     for update of lot
  loop
    if v_source.basis is not null then perform pg_advisory_xact_lock(hashtextextended(p_product_id::text||':'||v_source.basis::text,0));v_stock:=private.qb_physical_stock(p_product_id,v_source.basis);else select stock_current into v_stock from public.products where id=p_product_id;end if;
    v_available := v_source.available;
    while v_available > 0 and v_stock > 0 loop
      select request.* into v_request
        from public.qb_same_day_reconciliation_requests request
        join public.qb_order_delivery_movements delivery on delivery.id = request.delivery_movement_id
        join public.qb_order_preparation_items prep on prep.id=delivery.preparation_item_id
        join public.qb_order_items item on item.id=prep.order_item_id
       where request.product_id = p_product_id
         and item.physical_inventory_unit_id is not distinct from v_source.basis
         and request.operational_date <= p_operational_date
         and request.classification = 'pending'
         and request.cancelled_at is null
         and request.status <> 'cancelled'
         and request.pending_quantity - request.reconciled_quantity >= case when v_source.basis is null then 0.001 else 0.000001 end
       order by delivery.delivered_at,delivery.id,request.id
       limit 1 for update of request;
      exit when not found;
      v_amount := trunc(least(v_available,v_stock,v_request.pending_quantity-v_request.reconciled_quantity),case when v_source.basis is null then 3 else 6 end);
      exit when v_amount <= 0;
      v_after := v_stock-v_amount;
      insert into public.inventory_movements(product_id,movement_type,quantity,stock_before,stock_after,reason,notes,created_by,physical_inventory_unit_id)
      values(p_product_id,'salida',v_amount,v_stock,v_after,'Conciliación de entrega QB',
        'Conciliación '||v_request.id::text||', pedido '||v_request.order_id::text||', ingreso '||v_source.source_id::text,p_actor_id,v_source.basis)
      returning id into v_inventory_movement_id;
      if v_source.basis is null then update public.products set stock_current=v_after where id=p_product_id;end if;
      insert into public.qb_same_day_reconciliation_allocations(
        request_id,source_receipt_movement_id,inventory_movement_id,quantity,allocated_by
      ) values(v_request.id,v_source.source_id,v_inventory_movement_id,v_amount,p_actor_id);
      perform private.consume_inventory_fifo_for_reconciliation(
        v_request.delivery_movement_id,v_inventory_movement_id,p_product_id,v_amount
      );
      update public.qb_same_day_reconciliation_requests
         set reconciled_quantity=reconciled_quantity+v_amount,
             status=case when reconciled_quantity+v_amount >= pending_quantity then 'reconciled' else 'partial' end,
             updated_at=now()
       where id=v_request.id;
      v_available:=v_available-v_amount;
      v_stock:=v_after;
      v_allocation_total:=v_allocation_total+v_amount;
    end loop;
  end loop;
  return v_allocation_total;
end;
$function$;

create or replace function private.reconcile_qb_physical_lot_after_insert()
returns trigger language plpgsql security definer set search_path=pg_catalog as $$
declare receipt uuid; actor uuid; day date;
begin
 if new.physical_inventory_unit_id is null or new.source_receipt_movement_id is null then return new;end if;
 select r.id,r.confirmed_by,(r.confirmed_at at time zone 'America/La_Paz')::date into receipt,actor,day from public.qb_merchandise_receipt_movements m join public.qb_merchandise_receipts r on r.id=m.receipt_id where m.id=new.source_receipt_movement_id and r.status='confirmado' and m.movement_role='direct_entry';
 if receipt is not null then perform private.reconcile_qb_same_day_pending_for_product(new.product_id,day,receipt,actor);end if;
 return new;
end $$;
revoke all on function private.reconcile_qb_physical_lot_after_insert() from public,anon,authenticated;
drop trigger if exists reconcile_qb_physical_lot_after_insert on public.inventory_lots;
create trigger reconcile_qb_physical_lot_after_insert after insert on public.inventory_lots for each row execute function private.reconcile_qb_physical_lot_after_insert();


alter table public.inventory_lots add column if not exists source_inventory_adjustment_id uuid references public.inventory_movements(id) on delete restrict;
create unique index if not exists inventory_lots_adjustment_source_idx on public.inventory_lots(source_inventory_adjustment_id) where source_inventory_adjustment_id is not null;
alter table public.inventory_lots drop constraint if exists inventory_lots_source_provenance_check;
alter table public.inventory_lots add constraint inventory_lots_source_provenance_check check (
 (source_inventory_adjustment_id is null and ((source_receipt_movement_id is not null and source_delivery_compensation_id is null and source_delivery_undo_consumption_id is null) or (source_receipt_movement_id is null and source_delivery_compensation_id is not null)))
 or (source_inventory_adjustment_id is not null and source_receipt_movement_id is null and source_delivery_compensation_id is null and source_delivery_undo_consumption_id is null and physical_inventory_unit_id is not null));
alter table public.inventory_lot_writeoffs add column if not exists inventory_adjustment_id uuid references public.inventory_movements(id) on delete restrict;
create or replace function public.register_qb_physical_inventory_adjustment(p_product uuid,p_unit uuid,p_type text,p_quantity numeric,p_expected_stock numeric,p_unit_cost numeric,p_reason text,p_notes text,p_key uuid)
returns uuid language plpgsql security definer set search_path=pg_catalog as $$
declare actor uuid:=auth.uid(); old_stock numeric; new_stock numeric; delta numeric; needed numeric; take numeric; lot record; fingerprint text;
begin
 if actor is null or not coalesce(public.current_user_role() in ('admin','administrador','inventario'),false) then raise exception 'No tienes permiso para ajustar inventario.' using errcode='42501';end if;
 if p_key is null or p_product is null or p_unit is null or p_type is null or p_type not in ('entrada','salida','ajuste','merma') or p_quantity is null or p_quantity<0 or p_quantity>999999999 or p_quantity<>round(p_quantity,6) or p_quantity::text in ('NaN','Infinity','-Infinity') or p_type<>'ajuste' and p_quantity=0 or length(trim(coalesce(p_reason,''))) not between 3 and 500 or length(coalesce(p_notes,''))>2000 then raise exception 'Revisa unidad, cantidad y motivo.';end if;
 if p_unit_cost is not null and (p_unit_cost<0 or p_unit_cost>999999999 or p_unit_cost::text in ('NaN','Infinity','-Infinity')) then raise exception 'Costo inválido.';end if;
 fingerprint:=md5(jsonb_build_array(p_product,p_unit,p_type,p_quantity,p_unit_cost,p_reason,p_notes)::text);
 perform pg_advisory_xact_lock(hashtextextended(p_key::text,0));
 if exists(select 1 from public.inventory_movements where id=p_key) then
  if exists(select 1 from public.audit_logs where entity_id=p_key and user_id=actor and action='adjust_qb_physical_inventory' and metadata->>'fingerprint'=fingerprint) then return p_key;end if;
  raise exception 'La clave del ajuste ya corresponde a otra operación.' using errcode='23505';
 end if;
 perform 1 from public.products where id=p_product and is_active for update;if not found then raise exception 'Producto no disponible.';end if;
 if private.qb_physical_inventory_base(p_unit) is distinct from p_unit or not exists(select 1 from public.inventory_lots where product_id=p_product and physical_inventory_unit_id=p_unit) then raise exception 'El producto no tiene un saldo independiente en esa unidad.';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_product::text||':'||p_unit::text,0));old_stock:=private.qb_physical_stock(p_product,p_unit);
 if p_expected_stock is distinct from old_stock then raise exception 'El saldo cambió. Recarga antes de ajustar.' using errcode='40001';end if;
 new_stock:=case p_type when 'ajuste' then p_quantity when 'entrada' then old_stock+p_quantity else old_stock-p_quantity end;
 if new_stock<0 then raise exception 'El ajuste no puede dejar saldo físico negativo.';end if;
 delta:=new_stock-old_stock;if delta=0 then raise exception 'El ajuste no cambia el saldo.';end if;
 insert into public.inventory_movements(id,product_id,movement_type,quantity,stock_before,stock_after,reason,notes,created_by,physical_inventory_unit_id) values(p_key,p_product,p_type,abs(delta),old_stock,new_stock,p_reason,p_notes,actor,p_unit);
 if delta>0 then
  insert into public.inventory_lots(product_id,initial_quantity,remaining_quantity,unit_cost,received_at,physical_inventory_unit_id,source_inventory_adjustment_id) values(p_product,delta,delta,p_unit_cost,clock_timestamp(),p_unit,p_key);
 else
  needed:=-delta;
  for lot in select * from public.inventory_lots where product_id=p_product and physical_inventory_unit_id=p_unit and remaining_quantity>0 order by received_at,created_at,id for update loop
   exit when needed<=0;take:=least(needed,lot.remaining_quantity);
   update public.inventory_lots set remaining_quantity=remaining_quantity-take where id=lot.id;
   insert into public.inventory_lot_writeoffs(lot_id,quantity,unit_cost,inventory_adjustment_id) values(lot.id,take,lot.unit_cost,p_key);needed:=needed-take;
  end loop;
  if needed>0 then raise exception 'Los lotes no concilian con el saldo físico.';end if;
 end if;
 insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata) values(actor,'adjust_qb_physical_inventory','inventory_movement',p_key,jsonb_build_object('fingerprint',fingerprint,'physical_inventory_unit_id',p_unit,'stock_before',old_stock,'stock_after',new_stock,'unit_cost',p_unit_cost,'cost_known',p_unit_cost is not null));
 return p_key;
end $$;
revoke all on function public.register_qb_physical_inventory_adjustment(uuid,uuid,text,numeric,numeric,numeric,text,text,uuid) from public,anon;
grant execute on function public.register_qb_physical_inventory_adjustment(uuid,uuid,text,numeric,numeric,numeric,text,text,uuid) to authenticated;

CREATE OR REPLACE FUNCTION public.snapshot_fifo_cost_for_new_receipt_line()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_pricing_mode text;
  v_delivery_count integer;
  v_delivery public.qb_order_delivery_movements%rowtype;
  v_delivery_item public.qb_order_delivery_items%rowtype;
  v_reconciled_qty numeric(18, 6) := 0;
  v_external_qty numeric(18, 6) := 0;
  v_unreconciled_external numeric(18, 6) := 0;
  v_expected_fifo_qty numeric(18, 6) := 0;
  v_consumed_qty numeric(18, 6) := 0;
  v_fifo_total_cost numeric(20, 8) := 0;
  v_unknown_count integer := 0;
  v_last_purchase_line_id uuid;
  v_ref_unit_id uuid;
  v_ref_price numeric(20, 8);
  v_factor_total numeric;
begin
  select receipt.pricing_mode
    into v_pricing_mode
    from public.qb_receipts receipt
   where receipt.id = new.receipt_id;

  if v_pricing_mode is distinct from 'line_cost_markup' then
    return new;
  end if;

  -- Clean initialization: never inherit legacy rules, Provisión precharge,
  -- unconsumed warehouse purchases, or prior manual receipt memory.
  new.cost_base_unit_snapshot := null;
  new.cost_total_input_precise := null;
  new.cost_total_precise := null;
  new.cost_source := null;
  new.receipt_cost_saved_at := null;
  new.sale_price_independent_snapshot := false;
  new.cost_rule_id := null;
  new.cost_basis_snapshot := null;
  new.cost_rate_snapshot := null;
  new.cost_reference_unit_id_snapshot := null;
  new.cost_reference_unit_symbol_snapshot := null;
  new.cost_reference_factor_to_kg_snapshot := null;
  new.cost_quantity_snapshot := null;
  new.cost_rule_snapshot := null;
  new.cost_calculation_status := 'unconfigured';
  new.warehouse_purchase_line_id := null;
  new.purchase_cost_reference_unit_id := null;
  new.purchase_cost_reference_value := null;
  if new.order_input_mode = 'quantity' then
    new.base_price_used := null;
    new.final_unit_price := null;
    new.line_total := null;
    new.sale_total_precise := null;
    new.profit_unit_precise := null;
    new.profit_total_precise := null;
  end if;

  if new.preparation_item_id is null or coalesce(new.delivered_base_quantity, 0) <= 0 then
    return new;
  end if;

  select count(*)
    into v_delivery_count
    from public.qb_order_delivery_movements movement
   where movement.preparation_item_id = new.preparation_item_id;

  if v_delivery_count = 0 then
    return new;
  end if;

  select *
    into v_delivery
    from public.qb_order_delivery_movements movement
   where movement.preparation_item_id = new.preparation_item_id
   order by movement.confirmation_version desc nulls last, movement.delivered_at desc, movement.id desc
   limit 1;

  if not found then
    return new;
  end if;

  select *
    into v_delivery_item
    from public.qb_order_delivery_items item
   where item.id = v_delivery.delivery_item_id;

  select coalesce(req.reconciled_quantity, 0)
    into v_reconciled_qty
    from public.qb_same_day_reconciliation_requests req
   where req.delivery_movement_id = v_delivery.id;

  v_reconciled_qty := coalesce(v_reconciled_qty, 0);

  if v_delivery_item.id is not null then
    v_external_qty := greatest(
      coalesce(v_delivery_item.externally_sourced_base_quantity, 0),
      coalesce(v_delivery_item.external_definitive_base_quantity, 0)
        + coalesce(v_delivery_item.pending_incoming_base_quantity, 0)
        + coalesce(v_delivery_item.origin_review_base_quantity, 0)
    );
  else
    v_external_qty := greatest(
      coalesce(v_delivery.delivered_base_quantity, 0) - coalesce(v_delivery.warehouse_base_quantity, 0),
      0
    );
  end if;

  v_unreconciled_external := greatest(v_external_qty - v_reconciled_qty, 0);
  v_expected_fifo_qty := coalesce(v_delivery.warehouse_base_quantity, 0) + v_reconciled_qty;

  if v_expected_fifo_qty <= 0 or v_unreconciled_external > 0.000001 then
    return new;
  end if;

  select
    coalesce(sum(consumption.quantity_consumed), 0),
    coalesce(
      sum(round(consumption.quantity_consumed * coalesce(consumption.unit_cost, lot.unit_cost), 8))
      filter (
        where consumption.cost_status = 'known'
          and consumption.total_cost is not null
          and coalesce(consumption.unit_cost, lot.unit_cost) is not null
          and (coalesce(consumption.unit_cost, lot.unit_cost) > 0 or (coalesce(consumption.unit_cost, lot.unit_cost)=0 and consumption.physical_inventory_unit_id is not null))
      ),
      0
    ),
    count(*) filter (
      where consumption.cost_status <> 'known'
        or consumption.total_cost is null
        or coalesce(consumption.unit_cost, lot.unit_cost) is null
        or (coalesce(consumption.unit_cost, lot.unit_cost) < 0 or (coalesce(consumption.unit_cost, lot.unit_cost)=0 and consumption.physical_inventory_unit_id is null))
    )
    into v_consumed_qty, v_fifo_total_cost, v_unknown_count
    from public.inventory_lot_consumptions consumption
    left join public.inventory_lots lot on lot.id = consumption.lot_id
   where consumption.delivery_movement_id = v_delivery.id;

  if v_unknown_count = 0
     and abs(v_consumed_qty - v_expected_fifo_qty) <= 0.000001
     and v_fifo_total_cost >= 0 then
    select purchase_line.id, purchase_line.reference_unit_id, purchase_line.reference_price
      into v_last_purchase_line_id, v_ref_unit_id, v_ref_price
      from public.inventory_lot_consumptions consumption
      join public.inventory_lots lot on lot.id = consumption.lot_id
      join public.qb_merchandise_receipt_movements receipt_movement
        on receipt_movement.id = lot.source_receipt_movement_id
      join public.qb_merchandise_receipt_lines purchase_line
        on purchase_line.id = receipt_movement.line_id
     where consumption.delivery_movement_id = v_delivery.id
     order by lot.received_at desc, consumption.created_at desc, consumption.id desc
     limit 1;

    new.cost_total_input_precise := round(v_fifo_total_cost, 8);
    new.cost_base_unit_snapshot := round(v_fifo_total_cost / new.delivered_base_quantity, 8);
    new.cost_total_precise := round(v_fifo_total_cost, 8);
    new.cost_source := 'fifo';
    new.cost_calculation_status := 'ready';
    new.receipt_cost_saved_at := now();
    new.warehouse_purchase_line_id := v_last_purchase_line_id;
    new.purchase_cost_reference_unit_id := v_ref_unit_id;
    new.purchase_cost_reference_value := v_ref_price;

    v_factor_total := coalesce(new.distance_factor_percent, 0)
      + coalesce(new.exigency_factor_percent, 0)
      + coalesce(new.weather_factor_percent, 0)
      + coalesce(new.extraordinary_factor_percent, 0);

    if new.order_input_mode = 'amount_bs' then
      new.sale_total_precise := new.fixed_line_amount;
      new.line_total := new.fixed_line_amount;
      new.profit_unit_precise := round(new.fixed_line_amount / new.delivered_base_quantity - new.cost_base_unit_snapshot, 8);
      new.profit_total_precise := round(new.sale_total_precise - new.cost_total_precise, 8);
    else
      new.base_price_used := round(new.cost_base_unit_snapshot, 4);
      new.final_unit_price := round(new.cost_base_unit_snapshot * (1 + v_factor_total / 100), 4);
      new.sale_total_precise := round(new.delivered_base_quantity * new.cost_base_unit_snapshot * (1 + v_factor_total / 100), 8);
      new.line_total := round(new.sale_total_precise, 2);
      new.profit_unit_precise := round(new.cost_base_unit_snapshot * v_factor_total / 100, 8);
      new.profit_total_precise := round(new.sale_total_precise - new.cost_total_precise, 8);
    end if;
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_qb_receipt_lines_fifo_context(p_receipts uuid[])
 RETURNS TABLE(line_id uuid, warehouse_base_quantity numeric, external_base_quantity numeric, fifo_known_quantity numeric, fifo_known_total_cost numeric, fifo_unknown_quantity numeric, fifo_lot_count integer, fifo_lots_summary text, previous_purchase_cost_value numeric, previous_purchase_cost_unit_symbol text, previous_manual_cost_value numeric, previous_manual_cost_unit_symbol text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
begin
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin', 'administrador'), false) then
    raise exception 'Acceso denegado.' using errcode = '42501';
  end if;

  if p_receipts is null or coalesce(array_length(p_receipts, 1), 0) = 0 then
    return;
  end if;

  return query
  with target_lines as (
    select
      l.id as line_id,
      l.receipt_id,
      l.product_id,
      l.preparation_item_id,
      l.base_unit_id,
      l.base_unit_symbol,
      r.created_at as receipt_created_at,
      r.issued_at as receipt_issued_at,
      dm.id as delivery_movement_id,
      dm.delivered_at as delivery_at,
      dm.warehouse_base_quantity as raw_warehouse_qty,
      dm.delivered_base_quantity as raw_delivered_qty,
      di.id as delivery_item_id,
      di.externally_sourced_base_quantity,
      di.external_definitive_base_quantity,
      di.pending_incoming_base_quantity,
      di.origin_review_base_quantity,
      coalesce(req.reconciled_quantity, 0) as reconciled_qty,
      inv_u.symbol as inventory_unit_symbol
    from public.qb_receipt_lines l
    join public.qb_receipts r on r.id = l.receipt_id
    left join lateral (
      select m.*
        from public.qb_order_delivery_movements m
       where m.preparation_item_id = l.preparation_item_id
       order by m.confirmation_version desc nulls last, m.delivered_at desc, m.id desc
       limit 1
    ) dm on true
    left join public.qb_order_delivery_items di on di.id = dm.delivery_item_id
    left join public.qb_same_day_reconciliation_requests req on req.delivery_movement_id = dm.id
    left join public.qb_product_unit_settings pus on pus.product_id = l.product_id
    left join public.qb_order_preparation_items physical_prep on physical_prep.id=l.preparation_item_id
    left join public.qb_order_items physical_order on physical_order.id=physical_prep.order_item_id
    left join public.qb_units inv_u
      on inv_u.id = coalesce(physical_order.physical_inventory_unit_id,pus.base_inventory_unit_id, pus.inventory_unit_id, pus.base_unit_id)
   where r.id = any(p_receipts)
  ),
  fifo_stats as (
    select
      tl.line_id,
      coalesce(
        sum(c.quantity_consumed) filter (
          where c.cost_status = 'known'
            and c.total_cost is not null
            and coalesce(c.unit_cost, lot.unit_cost) is not null
            and (coalesce(c.unit_cost, lot.unit_cost) > 0 or (coalesce(c.unit_cost, lot.unit_cost)=0 and c.physical_inventory_unit_id is not null))
        ),
        0
      ) as known_qty,
      coalesce(
        sum(round(c.quantity_consumed * coalesce(c.unit_cost, lot.unit_cost), 8)) filter (
          where c.cost_status = 'known'
            and c.total_cost is not null
            and coalesce(c.unit_cost, lot.unit_cost) is not null
            and (coalesce(c.unit_cost, lot.unit_cost) > 0 or (coalesce(c.unit_cost, lot.unit_cost)=0 and c.physical_inventory_unit_id is not null))
        ),
        0
      ) as known_cost,
      coalesce(
        sum(c.quantity_consumed) filter (
          where c.cost_status <> 'known'
            or c.total_cost is null
            or coalesce(c.unit_cost, lot.unit_cost) is null
            or (coalesce(c.unit_cost, lot.unit_cost) < 0 or (coalesce(c.unit_cost, lot.unit_cost)=0 and c.physical_inventory_unit_id is null))
        ),
        0
      ) as unknown_qty,
      count(distinct c.lot_id) filter (
        where c.cost_status = 'known'
          and c.total_cost is not null
          and coalesce(c.unit_cost, lot.unit_cost) is not null
          and (coalesce(c.unit_cost, lot.unit_cost) > 0 or (coalesce(c.unit_cost, lot.unit_cost)=0 and c.physical_inventory_unit_id is not null))
      )::integer as lot_count,
      string_agg(
        case
          when c.cost_status = 'known'
               and c.total_cost is not null
               and coalesce(c.unit_cost, lot.unit_cost) is not null
               and (coalesce(c.unit_cost, lot.unit_cost) > 0 or (coalesce(c.unit_cost, lot.unit_cost)=0 and c.physical_inventory_unit_id is not null))
            then trim_scale(round(c.quantity_consumed, 4))::text
              || ' ' || coalesce(tl.inventory_unit_symbol, tl.base_unit_symbol)
              || ' × Bs '
              || case
                   when round(coalesce(c.unit_cost, lot.unit_cost), 4) <> round(coalesce(c.unit_cost, lot.unit_cost), 2)
                     then to_char(round(coalesce(c.unit_cost, lot.unit_cost), 4), 'FM999999990.0099')
                   else to_char(round(coalesce(c.unit_cost, lot.unit_cost), 2), 'FM999999990.00')
                 end
          else trim_scale(round(c.quantity_consumed, 4))::text
            || ' ' || coalesce(tl.inventory_unit_symbol, tl.base_unit_symbol)
            || ' × Sin costo'
        end,
        ' + '
        order by lot.received_at asc nulls first, c.created_at asc, c.id asc
      ) as lots_summary
    from target_lines tl
    join public.inventory_lot_consumptions c on c.delivery_movement_id = tl.delivery_movement_id
    left join public.inventory_lots lot on lot.id = c.lot_id
   group by tl.line_id
  ),
  latest_consumed_purchase as (
    select distinct on (tl.line_id)
      tl.line_id,
      coalesce(rm.line_id, cr.line_id) as latest_line_id
    from target_lines tl
    join public.inventory_lot_consumptions c on c.delivery_movement_id = tl.delivery_movement_id
    join public.inventory_lots lot on lot.id = c.lot_id
    left join public.qb_merchandise_receipt_movements rm on rm.id = lot.source_receipt_movement_id
    left join public.qb_merchandise_receipt_lines ml on ml.id = rm.line_id
    left join public.qb_merchandise_receipt_classification_results cr on cr.id = rm.classification_result_id
    left join public.qb_merchandise_receipt_lines cl on cl.id = cr.line_id
    left join public.qb_merchandise_receipts mr on mr.id = coalesce(ml.receipt_id, cl.receipt_id)
    where coalesce(rm.line_id, cr.line_id) is not null
    order by tl.line_id, coalesce(mr.confirmed_at, lot.received_at) desc, c.created_at desc
  ),
  prev_purchase as (
    select distinct on (tl.line_id)
      tl.line_id,
      pur.cost_value,
      tl.base_unit_symbol as unit_symbol
    from target_lines tl
    left join latest_consumed_purchase lcp on lcp.line_id = tl.line_id
    cross join lateral (
      select candidate.cost_value, candidate.event_at
      from (
        select
          private.qb_convert_unit_cost(
            case
              when ml.total_cost is not null and ml.total_cost > 0 and ml.base_quantity > 0
                then round(ml.total_cost / ml.base_quantity, 8)
              when ml.reference_price is not null and ml.reference_price > 0 and ml.reference_unit_id is not null
                then private.qb_convert_unit_cost(ml.reference_price, ml.reference_unit_id, ml.base_unit_id)
              else null
            end,
            ml.base_unit_id,
            tl.base_unit_id
          ) as cost_value,
          mr.confirmed_at as event_at,
          ml.created_at as line_created_at,
          ml.id as line_id
        from public.qb_merchandise_receipt_lines ml
        join public.qb_merchandise_receipts mr on mr.id = ml.receipt_id
        where ml.product_id = tl.product_id
          and not ml.requires_classification
          and mr.status = 'confirmado'
          and mr.confirmed_at <= coalesce(tl.delivery_at, tl.receipt_issued_at, tl.receipt_created_at)
          and (lcp.latest_line_id is null or ml.id <> lcp.latest_line_id)
        union all
        select
          private.qb_convert_unit_cost(
            round(cr.assigned_cost / cr.base_quantity, 8),
            ml.base_unit_id,
            tl.base_unit_id
          ) as cost_value,
          mr.confirmed_at as event_at,
          ml.created_at as line_created_at,
          ml.id as line_id
        from public.qb_merchandise_receipt_classification_results cr
        join public.qb_merchandise_receipt_lines ml on ml.id = cr.line_id
        join public.qb_merchandise_receipts mr on mr.id = ml.receipt_id
        where cr.output_type = 'product'
          and cr.output_product_id = tl.product_id
          and cr.base_quantity > 0
          and cr.assigned_cost > 0
          and mr.status = 'confirmado'
          and mr.confirmed_at <= coalesce(tl.delivery_at, tl.receipt_issued_at, tl.receipt_created_at)
          and (lcp.latest_line_id is null or ml.id <> lcp.latest_line_id)
      ) candidate
      where candidate.cost_value is not null
      order by candidate.event_at desc, candidate.line_created_at desc, candidate.line_id desc
      limit 1
    ) pur
    where pur.cost_value is not null
  ),
  prev_manual as (
    select distinct on (tl.line_id)
      tl.line_id,
      private.qb_convert_unit_cost(lp.cost_base_unit_snapshot, lp.base_unit_id, tl.base_unit_id) as cost_value,
      tl.base_unit_symbol as unit_symbol
    from target_lines tl
    join public.qb_receipt_lines lp on lp.product_id = tl.product_id
    join public.qb_receipts rp on rp.id = lp.receipt_id
    where rp.id <> tl.receipt_id
      and rp.status in ('borrador', 'emitido')
      and rp.pricing_mode = 'line_cost_markup'
      and lp.cost_source = 'manual'
      and lp.cost_base_unit_snapshot is not null
      and (coalesce(rp.issued_at, rp.created_at), rp.id)
        < (coalesce(tl.receipt_issued_at, tl.receipt_created_at), tl.receipt_id)
      and private.qb_convert_unit_cost(lp.cost_base_unit_snapshot, lp.base_unit_id, tl.base_unit_id) is not null
    order by tl.line_id, coalesce(lp.receipt_cost_saved_at, rp.issued_at, rp.created_at) desc, lp.id desc
  )
  select
    tl.line_id,
    case
      when tl.delivery_movement_id is null then null::numeric
      else coalesce(tl.raw_warehouse_qty, 0) + tl.reconciled_qty
    end as warehouse_base_quantity,
    case
      when tl.delivery_movement_id is null then null::numeric
      when tl.delivery_item_id is not null then
        greatest(
          greatest(
            coalesce(tl.externally_sourced_base_quantity, 0),
            coalesce(tl.external_definitive_base_quantity, 0)
              + coalesce(tl.pending_incoming_base_quantity, 0)
              + coalesce(tl.origin_review_base_quantity, 0)
          ) - tl.reconciled_qty,
          0
        )
      else greatest(coalesce(tl.raw_delivered_qty, 0) - coalesce(tl.raw_warehouse_qty, 0) - tl.reconciled_qty, 0)
    end as external_base_quantity,
    coalesce(fs.known_qty, 0)::numeric as fifo_known_quantity,
    coalesce(fs.known_cost, 0)::numeric as fifo_known_total_cost,
    coalesce(fs.unknown_qty, 0)::numeric as fifo_unknown_quantity,
    coalesce(fs.lot_count, 0)::integer as fifo_lot_count,
    fs.lots_summary,
    pp.cost_value as previous_purchase_cost_value,
    pp.unit_symbol as previous_purchase_cost_unit_symbol,
    pm.cost_value as previous_manual_cost_value,
    pm.unit_symbol as previous_manual_cost_unit_symbol
  from target_lines tl
  left join fifo_stats fs on fs.line_id = tl.line_id
  left join prev_purchase pp on pp.line_id = tl.line_id
  left join prev_manual pm on pm.line_id = tl.line_id;
end;
$function$;
CREATE OR REPLACE FUNCTION public.save_qb_physical_warehouse_purchase(p_line_id uuid, p_expected_updated_at timestamp with time zone, p_purchase jsonb, p_quantity numeric, p_unit_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare actor uuid:=auth.uid(); product uuid:=(p_purchase->>'product_id')::uuid; base uuid; chosen public.qb_units%rowtype; target public.qb_units%rowtype;
 line public.qb_merchandise_receipt_lines%rowtype; receipt uuid; snapshot uuid; independent uuid; original_base uuid; commercial numeric:=(p_purchase->>'quantity')::numeric;
 price numeric:=(p_purchase->>'unit_cost')::numeric; total numeric; physical numeric; label text:=trim(p_purchase->>'label'); ref uuid:=(p_purchase->>'reference_unit_id')::uuid;
 refprice numeric:=(p_purchase->>'reference_price')::numeric; origin text:=p_purchase->>'reference_price_origin'; proof jsonb; before_data jsonb;
begin
 if actor is null or not coalesce(public.current_user_role() in ('admin','administrador','inventario','supervisor'),false) then raise exception 'No tienes permiso para registrar compras.' using errcode='42501';end if;
 if not exists(select 1 from public.products p join public.qb_product_unit_settings s on s.product_id=p.id where p.id=product and p.is_active and s.is_qb_active) then raise exception 'Producto no disponible.';end if;
 select coalesce(base_inventory_unit_id,inventory_unit_id,base_unit_id) into original_base from public.qb_product_unit_settings where product_id=product;
 base:=private.qb_physical_inventory_base(p_unit_id);
 if base is null or p_quantity is null or p_quantity<=0 or p_quantity>999999999 or p_quantity::text in ('NaN','Infinity','-Infinity') then raise exception 'Selecciona una cantidad y unidad física válidas.';end if;
 if commercial is null or commercial<=0 or commercial>999999999 or commercial::text in ('NaN','Infinity','-Infinity') or price is null or price<0 or price>999999999 or price<>round(price,4) or price::text in ('NaN','Infinity','-Infinity') or label is null or length(label) not between 1 and 120 or length(coalesce(p_purchase->>'notes',''))>2000 then raise exception 'Revisa cantidad, precio y presentación comercial.';end if;
 select * into chosen from public.qb_units where id=p_unit_id;
 select * into target from public.qb_units where id=base;
 physical:=round(p_quantity*chosen.conversion_factor_to_base/target.conversion_factor_to_base,6);total:=round(commercial*price,4);independent:=case when base=original_base then null else base end;
 if physical<=0 then raise exception 'Cantidad física demasiado pequeña.';end if;
 if exists(select 1 from public.products where id=product and coalesce(is_qb_loss_product,false)) then raise exception 'No se puede cargar inventario de un producto de merma.';end if;
 if independent is not null and exists(select 1 from public.products p join public.qb_product_unit_settings s on s.product_id=p.id where p.id=product and (coalesce(p.requires_classification,false) or coalesce(s.is_classifiable,false))) then raise exception 'Este producto requiere la recepción clasificada de Ingresos; no admite un ingreso directo en otra unidad.';end if;
 if ref is not null and not exists(select 1 from public.qb_units where id=ref and is_active and dimension_id=target.dimension_id and conversion_factor_to_base>0) then raise exception 'Unidad referencial incompatible.';end if;
 if (ref is null)<>(refprice is null) or (refprice is null)<>(origin is null) then raise exception 'Referencia incompleta.';end if;
 if p_purchase->>'date' is null or label~'[[:cntrl:]]' then raise exception 'Fecha o presentación inválida.';end if;
 if refprice is not null and (ref is null or origin not in ('manual','calculated') or refprice<0 or refprice>999999 or refprice::text in ('NaN','Infinity','-Infinity')) then raise exception 'Referencia inválida.';end if;
 if origin='calculated' then select round(total/physical*conversion_factor_to_base/target.conversion_factor_to_base,8) into refprice from public.qb_units where id=ref;end if;
 proof:=jsonb_build_object('physical_inventory_unit_id',base,'actual_quantity',p_quantity,'actual_unit_id',p_unit_id,'actual_unit_symbol',chosen.symbol,'factor_to_base',chosen.conversion_factor_to_base/target.conversion_factor_to_base,'base_quantity',physical,'commercial_quantity',commercial,'commercial_unit',label,'inventory_basis',case when independent is null then 'original' else 'independent_physical_lots' end);
 if p_line_id is null then
  insert into public.qb_merchandise_receipts(receipt_date,created_by,updated_by) values((p_purchase->>'date')::date,actor,actor) returning id into receipt;
  insert into public.qb_merchandise_receipt_lines(receipt_id,product_id,source_kind,source_label,source_quantity,base_unit_id,base_unit_symbol,base_quantity,conversion_factor_to_base,unit_cost,total_cost,reference_unit_id,reference_price,reference_price_origin,notes,is_warehouse_purchase,actual_base_quantity_recorded,requires_classification,physical_inventory_unit_id)
  values(receipt,product,'commercial_unmeasured',label,commercial,base,target.symbol,physical,round(physical/commercial,9),price,total,ref,refprice,case when refprice is null then null else origin end,p_purchase->>'notes',true,true,false,independent) returning * into line;
 else
  select l.* into line from public.qb_merchandise_receipt_lines l join public.qb_merchandise_receipts r on r.id=l.receipt_id where l.id=p_line_id and l.is_warehouse_purchase and r.status='borrador' for update of l,r;
  if line.id is null or line.product_id<>product then raise exception 'Solo se puede editar el borrador original.';end if;
  if line.updated_at is distinct from p_expected_updated_at then raise exception 'QB_PURCHASE_DRAFT_CONFLICT' using errcode='40001';end if;
  before_data:=to_jsonb(line);receipt:=line.receipt_id;
  update public.qb_merchandise_receipt_lines set source_kind='commercial_unmeasured',source_unit_id=null,product_presentation_id=null,allowed_unit_id=null,source_label=label,source_quantity=commercial,base_unit_id=base,base_unit_symbol=target.symbol,base_quantity=physical,conversion_factor_to_base=round(physical/commercial,9),unit_cost=price,total_cost=total,reference_unit_id=ref,reference_price=refprice,reference_price_origin=case when refprice is null then null else origin end,notes=p_purchase->>'notes',actual_base_quantity_recorded=true,physical_inventory_unit_id=independent where id=line.id returning * into line;
 end if;
 insert into public.qb_conversion_snapshots(source_table,source_id,product_id,dimension_code,source_kind,source_label,source_quantity,base_unit_id,base_unit_symbol,base_quantity,conversion_factor_to_base,snapshot,created_by)
 values('qb_merchandise_receipt_lines',line.id,product,(select d.code from public.qb_unit_dimensions d where d.id=target.dimension_id),'commercial_unmeasured',label,commercial,base,target.symbol,physical,round(physical/commercial,9),proof,actor) returning id into snapshot;
 update public.qb_merchandise_receipt_lines set conversion_snapshot_id=snapshot where id=line.id;
 if independent is not null then
 perform private.remember_qb_physical_order_unit(product,label,base);
 perform private.remember_qb_physical_order_unit(product,target.symbol,base);end if;
 insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata) values(actor,'save_qb_physical_purchase','qb_merchandise_receipt_line',line.id,jsonb_build_object('before',before_data,'physical',proof,'total_cost',total));
 return receipt;
end $function$;
CREATE OR REPLACE FUNCTION private.remember_qb_physical_order_unit(p_product uuid, p_label text, p_base uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare label text:=upper(regexp_replace(trim(p_label),'\s+',' ','g')); dimension uuid; source uuid; option uuid;
begin
 if label is null or length(label) not between 1 and 120 or label~'[[:cntrl:]]' or private.qb_physical_inventory_base(p_base) is distinct from p_base then raise exception 'Unidad física o comercial inválida.';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_product::text||':'||label,0));
 select a.id into option from public.qb_product_allowed_units a join public.qb_units u on u.id=a.unit_id
 where a.product_id=p_product and a.usage_context='pedido' and a.physical_inventory_unit_id=p_base and upper(trim(u.symbol))=label;
 if option is not null then
  if not exists(select 1 from public.qb_product_allowed_units a join public.qb_units u on u.id=a.unit_id where a.id=option and a.is_active and u.is_active) then raise exception 'La unidad fue deshabilitada por administración.';end if;
  return option;
 end if;
 if exists(select 1 from public.qb_product_allowed_units a join public.qb_units u on u.id=a.unit_id where a.product_id=p_product and a.usage_context='pedido' and not a.is_active and upper(trim(u.symbol))=label) then raise exception 'La unidad fue deshabilitada por administración.';end if;
 select u.id into source from public.qb_units u join public.qb_units b on b.id=p_base where u.dimension_id=b.dimension_id and u.is_active and upper(u.symbol)=label and private.qb_physical_inventory_base(u.id)=p_base;
 if source is null then
  -- Only mass has the existing per-operation deferred-measurement contract.
  if not exists(select 1 from public.qb_units u join public.qb_unit_dimensions d on d.id=u.dimension_id where u.id=p_base and d.code='peso') then return null;end if;
  if exists(select 1 from public.qb_units u join public.qb_unit_dimensions d on d.id=u.dimension_id where upper(u.symbol)=label and d.code in ('peso','volumen')) then raise exception 'La unidad física comercial es incompatible o fue deshabilitada.';end if;
  insert into public.qb_unit_dimensions(code,name,base_unit_code) values('comercial','Etiquetas comerciales sin equivalencia física','etiqueta') on conflict(code) do nothing;
  select id into dimension from public.qb_unit_dimensions where code='comercial';
  insert into public.qb_units(dimension_id,code,name,symbol,conversion_factor_to_base,is_base,is_active)
   values(dimension,'commercial_'||md5(label),label,label,1,false,true) on conflict do nothing;
  select id into source from public.qb_units where code='commercial_'||md5(label);
 end if;
 if source is null or not exists(select 1 from public.qb_units where id=source and is_active) then raise exception 'La unidad comercial no está disponible o fue deshabilitada.';end if;
 insert into public.qb_product_allowed_units(product_id,usage_context,unit_id,physical_inventory_unit_id,is_active,is_default,min_quantity,quantity_step)
 values(p_product,'pedido',source,p_base,true,false,0.001,0.001) returning id into option;
 insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata) values(auth.uid(),'remember_qb_physical_order_unit','product',p_product,jsonb_build_object('label',label,'allowed_unit_id',option,'physical_inventory_unit_id',p_base,'fixed_equivalence',false));
 return option;
end $function$;
CREATE OR REPLACE FUNCTION public.ensure_qb_reception_unit_for_purchase(p_product_id uuid, p_unit_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_base_unit public.qb_units%rowtype;
  v_dimension_id uuid;
  v_dimension_code text;
  v_unit public.qb_units%rowtype;
  v_mapping_id uuid;
  v_inserted boolean := false;
begin
  select role into v_role
  from public.profiles
  where id = v_user_id and is_active = true;
  if v_user_id is null or not coalesce(v_role in ('administrador', 'inventario', 'supervisor'), false) then
    raise exception 'No tienes permisos para usar unidades de recepción en compras.';
  end if;

  select base.*
  into v_base_unit
  from public.products product
  join public.qb_product_unit_settings settings on settings.product_id = product.id
  join public.qb_units base on base.id = coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
  where product.id = p_product_id
    and product.is_active = true
    and settings.is_qb_active = true
    and base.is_active = true
  for share of product, settings, base;
  if v_base_unit.id is null then
    raise exception 'El producto no tiene una unidad base física activa.';
  end if;

  v_dimension_id := v_base_unit.dimension_id;
  select code into v_dimension_code
  from public.qb_unit_dimensions where id = v_dimension_id;
  if v_dimension_id is null or v_dimension_code is null then
    raise exception 'No se pudo determinar la dimensión física de la unidad base.';
  end if;

  select * into v_unit
  from public.qb_units
  where id = p_unit_id and is_active = true
  for share;
  if v_unit.id is null
    or v_unit.dimension_id is distinct from v_dimension_id
    or upper(replace(replace(trim(v_unit.symbol), '.', ''), ' ', '')) in ('BS', 'BOB')
    or (v_dimension_code = 'legacy_dump' and p_unit_id is distinct from v_base_unit.id)
    or (
      v_dimension_code = 'unidad'
      and p_unit_id is distinct from v_base_unit.id
      and v_unit.conversion_factor_to_base = 1
      and v_base_unit.conversion_factor_to_base = 1
    ) then
    raise exception 'La unidad seleccionada no es física o no tiene una equivalencia segura con el producto.';
  end if;

  select id, is_active into v_mapping_id, v_inserted
  from public.qb_product_allowed_units
  where product_id = p_product_id
    and usage_context = 'recepcion'
    and unit_id = p_unit_id
  for update;

  if v_mapping_id is not null then
    if not v_inserted then
      raise exception 'Esta unidad está deshabilitada para recepción de este producto.';
    end if;
    return v_mapping_id;
  end if;

  insert into public.qb_product_allowed_units (
    product_id, usage_context, unit_id, is_default, is_active,
    sort_order, notes, created_by, updated_by
  ) values (
    p_product_id, 'recepcion', p_unit_id, false, true,
    1000, 'Habilitada al seleccionar una unidad física compatible en Hoja de Compras.',
    v_user_id, v_user_id
  )
  on conflict (product_id,usage_context,unit_id,(coalesce(physical_inventory_unit_id,'00000000-0000-0000-0000-000000000000'::uuid))) where unit_id is not null
  do nothing
  returning id into v_mapping_id;

  if v_mapping_id is not null then
    v_inserted := true;
  else
    select id, is_active into v_mapping_id, v_inserted
    from public.qb_product_allowed_units
    where product_id = p_product_id
      and usage_context = 'recepcion'
      and unit_id = p_unit_id
    for update;
    if v_mapping_id is null or not v_inserted then
      raise exception 'No se pudo habilitar la unidad de recepción.';
    end if;
  end if;

  if v_inserted then
    insert into public.audit_logs (user_id, action, entity_type, entity_id, metadata)
    values (
      v_user_id,
      'create_qb_reception_unit',
      'product',
      p_product_id,
      jsonb_build_object(
        'allowed_unit_id', v_mapping_id,
        'unit_id', p_unit_id,
        'source', 'warehouse_purchase_selection'
      )
    );
  end if;

  return v_mapping_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_regularize_legacy_product_units(p_product_id uuid, p_target_unit_id uuid, p_confirmation text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_actor uuid := auth.uid();
  v_role text;
  v_product public.products%rowtype;
  v_setting public.qb_product_unit_settings%rowtype;
  v_target public.qb_units%rowtype;
  v_target_dimension text;
  v_existing public.qb_product_unit_regularization_audit%rowtype;
  v_legacy_ids uuid[];
  v_legacy_snapshot jsonb;
  v_setting_snapshot jsonb;
  v_after_snapshot jsonb;
  v_fk record;
  v_join text;
  v_fk_count bigint;
  v_context text;
  v_is_default boolean;
begin
  select role into v_role from public.profiles where id = v_actor and is_active = true;
  if v_actor is null or not coalesce(v_role in ('admin','administrador'), false) then
    raise exception 'Solo un administrador activo puede regularizar unidades heredadas.';
  end if;
  if p_confirmation is distinct from 'REGULARIZAR' then
    raise exception 'Confirma expresamente la regularización de este producto.';
  end if;

  select * into v_product from public.products where id=p_product_id for update;
  if not found then raise exception 'Producto no encontrado.'; end if;
  select * into v_setting from public.qb_product_unit_settings where product_id=p_product_id for update;
  if not found then raise exception 'Falta configuración QB del producto.'; end if;

  select * into v_existing from public.qb_product_unit_regularization_audit where product_id=p_product_id;
  if found then
    if v_existing.target_unit_id=p_target_unit_id
      and v_product.unit_id is not distinct from v_existing.new_catalog_unit_id
      and v_setting.base_unit_id=p_target_unit_id
      and v_setting.inventory_unit_id=p_target_unit_id
      and v_setting.base_inventory_unit_id=p_target_unit_id
      and v_setting.base_price_unit_id=p_target_unit_id
      and exists(select 1 from public.qb_product_allowed_units a where a.product_id=p_product_id and a.usage_context='inventario' and a.unit_id=p_target_unit_id and a.is_active)
      and exists(select 1 from public.qb_product_allowed_units a where a.product_id=p_product_id and a.usage_context='recepcion' and a.unit_id=p_target_unit_id and a.is_active)
      and exists(select 1 from public.qb_product_allowed_units a where a.product_id=p_product_id and a.usage_context='pedido' and a.unit_id=p_target_unit_id and a.is_active)
      and not exists (
        select 1 from public.qb_product_allowed_units a
        join public.qb_units u on u.id=a.unit_id
        join public.qb_unit_dimensions d on d.id=u.dimension_id
        where a.product_id=p_product_id and d.code='legacy_dump'
      ) then
      return jsonb_build_object('status','already_regularized','audit_id',v_existing.id);
    end if;
    raise exception 'Existe una auditoría previa, pero la configuración actual cambió; requiere revisión administrativa.';
  end if;

  if coalesce(v_product.stock_current,0)<>0 then raise exception 'El producto tiene stock; no se regularizó.'; end if;
  if not v_product.is_active or not v_setting.is_qb_active then
    raise exception 'El producto o su configuración QB están inactivos; no se crearán unidades operativas automáticamente.';
  end if;
  if coalesce(v_product.purchase_price,0)<>0 or coalesce(v_product.sale_price,0)<>0 or coalesce(v_setting.base_sale_price,0)<>0 then
    raise exception 'El producto tiene precios registrados; requiere revisión antes de cambiar unidad.';
  end if;
  if exists(select 1 from public.qb_product_presentations where product_id=p_product_id)
     or exists(select 1 from public.qb_conversion_snapshots where product_id=p_product_id) then
    raise exception 'El producto tiene presentaciones o snapshots de conversión; no se modificó.';
  end if;

  select * into v_target from public.qb_units where id=p_target_unit_id and is_active=true;
  if not found then raise exception 'Selecciona una unidad física activa.'; end if;
  select code into v_target_dimension from public.qb_unit_dimensions where id=v_target.dimension_id and is_active=true;
  if not ((v_target_dimension='peso' and lower(v_target.code)='kg' and upper(v_target.symbol)='KG')
       or (v_target_dimension='volumen' and lower(v_target.code) in ('l','litro','liter') and upper(v_target.symbol) in ('L','LT','LITRO'))) then
    raise exception 'La unidad objetivo debe ser la unidad base KG o L; no se aceptan equivalencias comerciales.';
  end if;

  if exists (
    select 1 from public.qb_product_allowed_units a
    join public.qb_units u on u.id=a.unit_id
    join public.qb_unit_dimensions d on d.id=u.dimension_id
    where a.product_id=p_product_id and d.code<>'legacy_dump' and d.code<>v_target_dimension
  ) then raise exception 'Existe una unidad permitida de otra dimensión que requiere revisión.'; end if;
  if exists(select 1 from public.qb_product_allowed_units where product_id=p_product_id and presentation_id is not null) then
    raise exception 'Una asociación permitida depende de una presentación; requiere revisión.';
  end if;

  -- Serialize edits to product-owned unit options while taking the snapshot
  -- and pruning; the product lock already prevents new FK-backed rows.
  perform 1 from public.qb_product_allowed_units where product_id=p_product_id for update;

  select coalesce(array_agg(a.id order by a.usage_context,a.created_at),array[]::uuid[]),
         coalesce(jsonb_agg(to_jsonb(a) order by a.usage_context,a.created_at),'[]'::jsonb)
    into v_legacy_ids,v_legacy_snapshot
  from public.qb_product_allowed_units a
  join public.qb_units u on u.id=a.unit_id
  join public.qb_unit_dimensions d on d.id=u.dimension_id
  where a.product_id=p_product_id and d.code='legacy_dump';
  if cardinality(v_legacy_ids)=0 then raise exception 'No hay asociaciones legacy_dump para regularizar.'; end if;

  -- Inspect every FK that points at allowed-unit IDs; presentation/configuration
  -- rows are also checked separately above. All dynamic identifiers come from
  -- PostgreSQL catalog metadata and are quoted before execution.
  for v_fk in
    select c.oid,c.conrelid,ns.nspname child_schema,cl.relname child_table,
      string_agg(format('c.%I = p.%I',ca.attname,pa.attname),' and ' order by k.ord) join_condition
    from pg_constraint c
    join pg_class cl on cl.oid=c.conrelid
    join pg_namespace ns on ns.oid=cl.relnamespace
    join unnest(c.conkey) with ordinality k(attnum,ord) on true
    join unnest(c.confkey) with ordinality fk(attnum,ord) on fk.ord=k.ord
    join pg_attribute ca on ca.attrelid=c.conrelid and ca.attnum=k.attnum
    join pg_attribute pa on pa.attrelid=c.confrelid and pa.attnum=fk.attnum
    where c.contype='f' and c.confrelid='public.qb_product_allowed_units'::regclass
      and c.conrelid<>'public.qb_product_allowed_units'::regclass
    group by c.oid,c.conrelid,ns.nspname,cl.relname
  loop
    v_join := v_fk.join_condition;
    execute format('select count(*) from %I.%I c join public.qb_product_allowed_units p on %s where p.id = any($1)',
      v_fk.child_schema,v_fk.child_table,v_join) into v_fk_count using v_legacy_ids;
    if v_fk_count>0 then
      raise exception 'Una unidad heredada tiene % referencias históricas en %.%; no se modificó.',v_fk_count,v_fk.child_schema,v_fk.child_table;
    end if;
  end loop;

  select to_jsonb(s) into v_setting_snapshot from public.qb_product_unit_settings s where s.product_id=p_product_id;

  -- Remove the incompatible associations only after proving they are unused.
  -- The existing physical-unit RPC retains all its independent safety checks
  -- and synchronizes the legacy product catalog inside this transaction.
  delete from public.qb_product_allowed_units where id=any(v_legacy_ids);
  perform public.set_qb_product_physical_unit_if_safe(p_product_id,p_target_unit_id);

  -- Add the explicit base unit to order, receipt, and inventory contexts.
  -- No legacy min/step/default values are copied. Keep product activation flags
  -- unchanged; disabled products remain disabled.
  foreach v_context in array array['pedido','inventario','recepcion'] loop
    select not exists(select 1 from public.qb_product_allowed_units a where a.product_id=p_product_id and a.usage_context=v_context and a.is_active and a.is_default)
      into v_is_default;
    insert into public.qb_product_allowed_units(product_id,usage_context,unit_id,presentation_id,is_default,quantity_step,min_quantity,is_active,sort_order,created_by,updated_by)
    values(p_product_id,v_context,p_target_unit_id,null,v_is_default,null,null,true,0,v_actor,v_actor)
    on conflict (product_id,usage_context,unit_id,(coalesce(physical_inventory_unit_id,'00000000-0000-0000-0000-000000000000'::uuid))) where unit_id is not null do update
      set is_active=true,updated_by=v_actor,updated_at=now();
  end loop;

  select coalesce(jsonb_agg(to_jsonb(a) order by a.usage_context,a.created_at),'[]'::jsonb)
    into v_after_snapshot from public.qb_product_allowed_units a where a.product_id=p_product_id;
  insert into public.qb_product_unit_regularization_audit(
    product_id,actor_profile_id,old_catalog_unit_id,new_catalog_unit_id,old_qb_settings,
    removed_allowed_units,resulting_allowed_units,target_unit_id
  ) values (
    p_product_id,v_actor,v_product.unit_id,(select unit_id from public.products where id=p_product_id),
    v_setting_snapshot,v_legacy_snapshot,v_after_snapshot,p_target_unit_id
  ) returning * into v_existing;

  insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
  values(v_actor,'regularize_legacy_product_units','product',p_product_id,
    jsonb_build_object('target_unit_id',p_target_unit_id,'removed_legacy_associations',cardinality(v_legacy_ids),'audit_id',v_existing.id));
  return jsonb_build_object('status','regularized','audit_id',v_existing.id,'removed_associations',cardinality(v_legacy_ids));
end;
$function$;
commit;
