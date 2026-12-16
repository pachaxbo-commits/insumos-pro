begin;
-- Deterministic full definition of the existing draft RPC. Only the measured
-- reference branch uses measured quantity before fixed estimates. The audit event
-- also records the original measurement unit/value/factor.
CREATE OR REPLACE FUNCTION public.update_qb_warehouse_purchase_draft(p_line_id uuid, p_expected_updated_at timestamp with time zone, p_source_quantity numeric, p_unit_cost numeric, p_allowed_unit_id uuid, p_commercial_label text, p_reference_unit_id uuid, p_reference_price numeric, p_reference_price_origin text, p_notes text, p_effective_quantity numeric, p_effective_unit_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_user uuid := auth.uid();
  v_role text;
  v_line public.qb_merchandise_receipt_lines%rowtype;
  v_allowed public.qb_product_allowed_units%rowtype;
  v_presentation public.qb_product_presentations%rowtype;
  v_source_unit public.qb_units%rowtype;
  v_base_unit public.qb_units%rowtype;
  v_effective_unit public.qb_units%rowtype;
  v_reference_unit public.qb_units%rowtype;
  v_source_kind text;
  v_source_unit_id uuid;
  v_presentation_id uuid;
  v_source_label text;
  v_factor numeric(18, 9);
  v_base_quantity numeric(18, 6);
  v_effective_base numeric(18, 6);
  v_total numeric(18, 4);
  v_reference_price numeric(20, 8);
  v_reference_origin text;
  v_snapshot jsonb;
  v_expected_base_unit_id uuid;
begin
  if v_user is null then raise exception 'Inicia sesión para editar la compra.'; end if;
  select role into v_role from public.profiles where id = v_user and is_active = true;
  if v_role is null or not coalesce(v_role in ('admin', 'administrador', 'inventario', 'supervisor'), false) then
    raise exception 'No tienes permisos para editar compras.';
  end if;
  if p_source_quantity is null or p_source_quantity <= 0 or p_source_quantity > 999999999
    or p_source_quantity::text in ('NaN','Infinity','-Infinity')
    or p_unit_cost is null or p_unit_cost < 0 or p_unit_cost > 999999999
    or p_unit_cost::text in ('NaN','Infinity','-Infinity') then
    raise exception 'Cantidad comercial o precio unitario inválido.';
  end if;
  if (p_allowed_unit_id is null) = (nullif(btrim(coalesce(p_commercial_label,'')), '') is null) then
    raise exception 'Selecciona una unidad configurada o escribe una presentación comercial.';
  end if;
  if length(coalesce(p_commercial_label,'')) > 120 or length(coalesce(p_notes,'')) > 2000 then
    raise exception 'La presentación u observación excede el límite permitido.';
  end if;
  if p_reference_price is not null and (p_reference_price < 0 or p_reference_price > 999999
    or p_reference_price::text in ('NaN','Infinity','-Infinity') or p_reference_unit_id is null) then
    raise exception 'Precio referencial o unidad inválidos.';
  end if;
  if p_reference_price is null and p_reference_price_origin is not null then
    raise exception 'El origen del precio referencial no coincide.';
  end if;
  if p_reference_price is not null and (p_reference_price_origin is null or p_reference_price_origin not in ('manual','calculated')) then
    raise exception 'El origen del precio referencial no es válido.';
  end if;
  if (p_effective_quantity is null) <> (p_effective_unit_id is null)
    or (p_effective_quantity is not null and (p_effective_quantity <= 0 or p_effective_quantity > 999999999
      or p_effective_quantity::text in ('NaN','Infinity','-Infinity'))) then
    raise exception 'Cantidad física efectiva o unidad inválida.';
  end if;

  select line.* into v_line
    from public.qb_merchandise_receipt_lines line
    join public.qb_merchandise_receipts receipt on receipt.id = line.receipt_id
   where line.id = p_line_id and line.is_warehouse_purchase = true
   for update of line;
  if not found then raise exception 'Compra no encontrada.'; end if;
  perform 1 from public.qb_merchandise_receipts where id = v_line.receipt_id for update;
  if (select status from public.qb_merchandise_receipts where id = v_line.receipt_id) <> 'borrador' then
    raise exception 'Solo se editan compras borrador; las compras confirmadas no se reescriben.';
  end if;
  if v_line.updated_at is distinct from p_expected_updated_at then
    raise exception 'QB_PURCHASE_ROW_CONFLICT: La compra cambió en otra sesión. Recarga antes de guardar.';
  end if;
  if exists (select 1 from public.qb_merchandise_receipt_movements where line_id = p_line_id)
    or exists (select 1 from public.qb_merchandise_receipt_classification_results where line_id = p_line_id) then
    raise exception 'No se puede editar una compra con movimientos o clasificación asociada.';
  end if;
  select * into v_base_unit from public.qb_units where id = v_line.base_unit_id and is_active = true;
  if v_base_unit.id is null or v_base_unit.conversion_factor_to_base <= 0 then
    raise exception 'La unidad física base del producto ya no está disponible.';
  end if;
  select coalesce(base_inventory_unit_id, inventory_unit_id, base_unit_id) into v_expected_base_unit_id
    from public.qb_product_unit_settings where product_id = v_line.product_id;
  if v_expected_base_unit_id is distinct from v_line.base_unit_id then
    raise exception 'La unidad base del producto cambió; solicita revisión antes de editar la compra.';
  end if;

  v_effective_base := null;
  if p_effective_quantity is not null then
    select * into v_effective_unit from public.qb_units
     where id = p_effective_unit_id and is_active = true;
    if v_effective_unit.id is null or v_effective_unit.dimension_id <> v_base_unit.dimension_id
      or v_effective_unit.conversion_factor_to_base <= 0 then
      raise exception 'La unidad física debe ser activa y compatible con la unidad base del producto.';
    end if;
    v_effective_base := round(p_effective_quantity * v_effective_unit.conversion_factor_to_base
      / v_base_unit.conversion_factor_to_base, 6);
    if v_effective_base <= 0 then raise exception 'La cantidad física efectiva es demasiado pequeña.'; end if;
  end if;

  if p_allowed_unit_id is null then
    v_source_kind := 'commercial_unmeasured';
    v_source_unit_id := null;
    v_presentation_id := null;
    v_source_label := btrim(p_commercial_label);
    if v_effective_base is null then
      v_factor := 0;
      v_base_quantity := 0;
    else
      v_factor := round(v_effective_base / p_source_quantity, 9);
      v_base_quantity := v_effective_base;
    end if;
  else
    select * into v_allowed from public.qb_product_allowed_units
     where id = p_allowed_unit_id and product_id = v_line.product_id
       and usage_context = 'recepcion' and is_active = true;
    if v_allowed.id is null then raise exception 'La presentación no está habilitada para este producto.'; end if;
    if v_allowed.unit_id is not null then
      select * into v_source_unit from public.qb_units
       where id = v_allowed.unit_id and is_active = true;
      if v_source_unit.id is null or v_source_unit.dimension_id <> v_base_unit.dimension_id
        or v_source_unit.conversion_factor_to_base <= 0 then
        raise exception 'La unidad comercial no es compatible con la unidad física base.';
      end if;
      v_source_kind := 'universal_unit';
      v_source_unit_id := v_source_unit.id;
      v_presentation_id := null;
      v_source_label := v_source_unit.name || ' (' || v_source_unit.symbol || ')';
      v_factor := round(v_source_unit.conversion_factor_to_base / v_base_unit.conversion_factor_to_base, 9);
    else
      select * into v_presentation from public.qb_product_presentations
       where id = v_allowed.presentation_id and product_id = v_line.product_id
         and is_active = true and allow_purchase = true;
      select * into v_source_unit from public.qb_units
       where id = v_presentation.base_unit_id and is_active = true;
      if v_presentation.id is null or v_source_unit.id is null
        or v_source_unit.dimension_id <> v_base_unit.dimension_id
        or v_presentation.conversion_factor_to_base <= 0 then
        raise exception 'La presentación no tiene conversión compatible con la unidad base.';
      end if;
      v_source_kind := 'product_presentation';
      v_source_unit_id := null;
      v_presentation_id := v_presentation.id;
      v_source_label := v_presentation.name || ' (' || v_presentation.symbol || ')';
      v_factor := round(v_presentation.conversion_factor_to_base * v_source_unit.conversion_factor_to_base
        / v_base_unit.conversion_factor_to_base, 9);
    end if;
    v_base_quantity := coalesce(v_effective_base, round(p_source_quantity * v_factor, 6));
    if v_effective_base is not null then v_factor := round(v_base_quantity / p_source_quantity, 9); end if;
  end if;
  if v_factor < 0 or (v_source_kind <> 'commercial_unmeasured' and v_factor <= 0) then
    raise exception 'La equivalencia de compra no es válida.';
  end if;
  v_total := round(p_source_quantity * p_unit_cost, 4);

  v_reference_price := p_reference_price;
  v_reference_origin := p_reference_price_origin;
  if v_reference_price is not null then
    select * into v_reference_unit from public.qb_units
     where id = p_reference_unit_id and is_active = true;
    if v_reference_unit.id is null or v_reference_unit.dimension_id <> v_base_unit.dimension_id
      or v_reference_unit.conversion_factor_to_base <= 0 then
      raise exception 'La unidad referencial debe ser activa y compatible con el producto.';
    end if;
    if v_reference_origin = 'calculated' then
      if v_effective_base is not null then
        v_reference_price := round(v_total / v_base_quantity
          * v_reference_unit.conversion_factor_to_base / v_base_unit.conversion_factor_to_base, 8);
      elsif v_source_kind <> 'commercial_unmeasured' then
        v_reference_price := round(p_unit_cost * v_reference_unit.conversion_factor_to_base
          / (v_source_unit.conversion_factor_to_base * (case when v_source_kind = 'product_presentation' then v_presentation.conversion_factor_to_base else 1 end)), 8);
      else
        v_reference_price := null;
        v_reference_origin := null;
      end if;
    end if;
  end if;

  update public.qb_merchandise_receipt_lines set
    allowed_unit_id = p_allowed_unit_id,
    source_kind = v_source_kind,
    source_unit_id = v_source_unit_id,
    product_presentation_id = v_presentation_id,
    source_label = v_source_label,
    source_quantity = p_source_quantity,
    unit_cost = p_unit_cost,
    total_cost = v_total,
    conversion_factor_to_base = v_factor,
    base_quantity = v_base_quantity,
    actual_base_quantity_recorded = v_effective_base is not null,
    reference_unit_id = case when v_reference_price is null then null else p_reference_unit_id end,
    reference_price = v_reference_price,
    reference_price_origin = v_reference_origin,
    notes = nullif(btrim(coalesce(p_notes,'')),''),
    updated_by = v_user,
    updated_at = now()
  where id = p_line_id;

  update public.qb_conversion_snapshots set
    source_kind = v_source_kind,
    source_unit_id = v_source_unit_id,
    product_presentation_id = v_presentation_id,
    source_label = v_source_label,
    source_quantity = p_source_quantity,
    base_quantity = v_base_quantity,
    conversion_factor_to_base = v_factor,
    snapshot = snapshot || jsonb_build_object('allowed_unit_id', p_allowed_unit_id,
      'warehouse_purchase_actual_base_quantity', v_effective_base,
      'measured_by', case when v_effective_base is null then null else v_user::text end,
      'measured_at', case when v_effective_base is null then null else now()::text end)
  where id = v_line.conversion_snapshot_id
    and source_table = 'qb_merchandise_receipt_lines' and source_id = p_line_id;
  if not found then raise exception 'Snapshot de conversión no encontrado.'; end if;

  insert into public.audit_logs(user_id, action, entity_type, entity_id, metadata)
  values (v_user, 'update_qb_warehouse_purchase_draft', 'qb_merchandise_receipt_line', p_line_id,
    jsonb_build_object('receipt_id', v_line.receipt_id, 'source_quantity', p_source_quantity,
      'unit_cost', p_unit_cost, 'total_cost', v_total, 'source_label', v_source_label,
      'effective_base_quantity', v_effective_base,
      'effective_quantity', p_effective_quantity, 'effective_unit_id', p_effective_unit_id,
      'effective_unit_symbol', v_effective_unit.symbol, 'effective_factor_to_base', v_effective_unit.conversion_factor_to_base,
      'inventory_factor_to_base', v_base_unit.conversion_factor_to_base));
  return p_line_id;
end;
$function$;



-- The audited confirmed-purchase correction applies the same measured-reference priority.
CREATE OR REPLACE FUNCTION public.rectify_qb_confirmed_warehouse_purchase(p_line_id uuid, p_expected_updated_at timestamp with time zone, p_product_id uuid, p_source_quantity numeric, p_unit_cost numeric, p_allowed_unit_id uuid, p_commercial_label text, p_reference_unit_id uuid, p_reference_price numeric, p_reference_price_origin text, p_notes text, p_effective_quantity numeric, p_effective_unit_id uuid, p_reason text, p_idempotency_key uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_user uuid := auth.uid();
  v_role text;
  v_line public.qb_merchandise_receipt_lines%rowtype;
  v_receipt public.qb_merchandise_receipts%rowtype;
  v_allowed public.qb_product_allowed_units%rowtype;
  v_presentation public.qb_product_presentations%rowtype;
  v_source_unit public.qb_units%rowtype;
  v_base_unit public.qb_units%rowtype;
  v_effective_unit public.qb_units%rowtype;
  v_reference_unit public.qb_units%rowtype;
  v_source_kind text;
  v_source_unit_id uuid;
  v_presentation_id uuid;
  v_source_label text;
  v_dimension_code text;
  v_factor numeric(18, 9);
  v_new_base_quantity numeric(18, 6);
  v_effective_base numeric(18, 6);
  v_total numeric(18, 4);
  v_reference_price numeric(20, 8);
  v_reference_origin text;
  v_expected_base_unit_id uuid;
  v_old_lot public.inventory_lots%rowtype;
  v_old_receipt_movement public.qb_merchandise_receipt_movements%rowtype;
  v_old_inventory_movement public.inventory_movements%rowtype;
  v_old_stock numeric(18, 3);
  v_new_stock numeric(18, 3);
  v_old_stock_after numeric(18, 3);
  v_new_stock_after numeric(18, 3);
  v_old_product_name text;
  v_new_product_name text;
  v_event_id uuid := gen_random_uuid();
  v_reversal_movement_id uuid := gen_random_uuid();
  v_replacement_movement_id uuid := gen_random_uuid();
  v_replacement_receipt_movement_id uuid := gen_random_uuid();
  v_snapshot_id uuid := gen_random_uuid();
  v_reason text := btrim(coalesce(p_reason, ''));
  v_fingerprint text;
  v_existing public.qb_warehouse_purchase_rectifications%rowtype;
  v_before jsonb;
  v_after jsonb;
  v_receipt_status text;
begin
  if v_user is null then raise exception 'Inicia sesión para rectificar la compra.'; end if;
  select role into v_role from public.profiles where id = v_user and is_active = true;
  if v_role is null or v_role not in ('admin', 'administrador') then
    raise exception 'Solo un administrador activo puede rectificar compras confirmadas.';
  end if;
  if p_idempotency_key is null then raise exception 'Clave de operación inválida.'; end if;
  if length(v_reason) < 8 or length(v_reason) > 500 then
    raise exception 'Escribe un motivo de rectificación de 8 a 500 caracteres.';
  end if;
  if p_product_id is null or p_line_id is null or p_expected_updated_at is null then
    raise exception 'Compra o producto inválido; recarga la hoja e intenta de nuevo.';
  end if;

  v_fingerprint := md5(jsonb_build_object(
    'line_id', p_line_id, 'product_id', p_product_id,
    'source_quantity', p_source_quantity, 'unit_cost', p_unit_cost,
    'allowed_unit_id', p_allowed_unit_id, 'commercial_label', nullif(btrim(coalesce(p_commercial_label, '')), ''),
    'reference_unit_id', p_reference_unit_id, 'reference_price', p_reference_price,
    'reference_price_origin', p_reference_price_origin, 'notes', nullif(btrim(coalesce(p_notes, '')), ''),
    'effective_quantity', p_effective_quantity, 'effective_unit_id', p_effective_unit_id,
    'reason', v_reason
  )::text);

  select * into v_existing from public.qb_warehouse_purchase_rectifications
   where idempotency_key = p_idempotency_key for update;
  if found then
    if v_existing.line_id <> p_line_id or v_existing.actor_id <> v_user
      or v_existing.request_fingerprint <> v_fingerprint then
      raise exception 'QB_PURCHASE_RECTIFICATION_IDEMPOTENCY_CONFLICT: la clave ya se usó con otros datos.';
    end if;
    return jsonb_build_object('rectification_id', v_existing.id, 'replayed', true,
      'previous_snapshot', v_existing.previous_snapshot, 'corrected_snapshot', v_existing.corrected_snapshot,
      'reversal_movement_id', v_existing.reversal_movement_id,
      'replacement_movement_id', v_existing.replacement_movement_id);
  end if;

  select * into v_line from public.qb_merchandise_receipt_lines
   where id = p_line_id and is_warehouse_purchase = true for update;
  if not found then raise exception 'Compra de almacén no encontrada.'; end if;
  select * into v_receipt from public.qb_merchandise_receipts
   where id = v_line.receipt_id for update;
  if v_receipt.status <> 'confirmado' then
    raise exception 'Solo se rectifican compras confirmadas; utiliza la edición de borradores para una compra sin confirmar.';
  end if;
  if v_line.updated_at is distinct from p_expected_updated_at then
    raise exception 'QB_PURCHASE_RECTIFICATION_CONFLICT: la compra cambió desde que abriste la rectificación; recarga la hoja.';
  end if;

  -- Check a second time after locking the receipt/line so two simultaneous
  -- replays with the same idempotency key return the first committed result.
  select * into v_existing from public.qb_warehouse_purchase_rectifications
   where idempotency_key = p_idempotency_key for update;
  if found then
    if v_existing.line_id <> p_line_id or v_existing.actor_id <> v_user
      or v_existing.request_fingerprint <> v_fingerprint then
      raise exception 'QB_PURCHASE_RECTIFICATION_IDEMPOTENCY_CONFLICT: la clave ya se usó con otros datos.';
    end if;
    return jsonb_build_object('rectification_id', v_existing.id, 'replayed', true,
      'previous_snapshot', v_existing.previous_snapshot, 'corrected_snapshot', v_existing.corrected_snapshot,
      'reversal_movement_id', v_existing.reversal_movement_id,
      'replacement_movement_id', v_existing.replacement_movement_id);
  end if;

  if p_source_quantity is null or p_source_quantity <= 0 or p_source_quantity > 999999999
    or p_source_quantity::text in ('NaN', 'Infinity', '-Infinity')
    or p_unit_cost is null or p_unit_cost < 0 or p_unit_cost > 999999999
    or p_unit_cost::text in ('NaN', 'Infinity', '-Infinity') then
    raise exception 'Cantidad comercial o costo unitario inválido.';
  end if;
  if (p_allowed_unit_id is null) = (nullif(btrim(coalesce(p_commercial_label, '')), '') is null) then
    raise exception 'Selecciona una unidad configurada o escribe una presentación comercial.';
  end if;
  if length(coalesce(p_commercial_label, '')) > 120 or length(coalesce(p_notes, '')) > 2000 then
    raise exception 'La presentación u observación excede el límite permitido.';
  end if;
  if p_reference_price is not null and (p_reference_price < 0 or p_reference_price > 999999
    or p_reference_price::text in ('NaN', 'Infinity', '-Infinity') or p_reference_unit_id is null) then
    raise exception 'Precio referencial o unidad inválidos.';
  end if;
  if p_reference_price is null and p_reference_price_origin is not null then
    raise exception 'El origen del precio referencial no coincide.';
  end if;
  if p_reference_price is not null and (p_reference_price_origin is null
    or p_reference_price_origin not in ('manual', 'calculated')) then
    raise exception 'El origen del precio referencial no es válido.';
  end if;
  if (p_effective_quantity is null) <> (p_effective_unit_id is null)
    or (p_effective_quantity is not null and (p_effective_quantity <= 0 or p_effective_quantity > 999999999
      or p_effective_quantity::text in ('NaN', 'Infinity', '-Infinity'))) then
    raise exception 'Cantidad física efectiva o unidad inválida.';
  end if;

  -- Lock source and destination products in a deterministic order before any stock change.
  perform product.id from public.products product
   where product.id in (v_line.product_id, p_product_id)
   order by product.id for update;
  select name into v_old_product_name from public.products where id = v_line.product_id;
  select name into v_new_product_name from public.products where id = p_product_id and is_active = true;
  if v_new_product_name is null then raise exception 'El producto corregido no existe o está inactivo.'; end if;
  select stock_current into v_old_stock from public.products where id = v_line.product_id;
  if v_old_stock is null then raise exception 'El producto original ya no existe.'; end if;
  if p_product_id = v_line.product_id then v_new_stock := v_old_stock;
  else select stock_current into v_new_stock from public.products where id = p_product_id;
  end if;

  select coalesce(base_inventory_unit_id, inventory_unit_id, base_unit_id)
    into v_expected_base_unit_id from public.qb_product_unit_settings where product_id = p_product_id;
  if v_expected_base_unit_id is null then raise exception 'El producto corregido no tiene unidad física base configurada.'; end if;
  select * into v_base_unit from public.qb_units where id = v_expected_base_unit_id and is_active = true;
  if v_base_unit.id is null or v_base_unit.conversion_factor_to_base <= 0 then
    raise exception 'La unidad física base del producto corregido no está disponible.';
  end if;
  select code into v_dimension_code from public.qb_unit_dimensions
   where id = v_base_unit.dimension_id and is_active = true;
  if v_dimension_code is null then raise exception 'La dimensión física del producto corregido no está disponible.'; end if;

  v_effective_base := null;
  if p_effective_quantity is not null then
    select * into v_effective_unit from public.qb_units where id = p_effective_unit_id and is_active = true;
    if v_effective_unit.id is null or v_effective_unit.dimension_id <> v_base_unit.dimension_id
      or v_effective_unit.conversion_factor_to_base <= 0 then
      raise exception 'La unidad física debe ser activa y compatible con la unidad base del producto corregido.';
    end if;
    v_effective_base := round(p_effective_quantity * v_effective_unit.conversion_factor_to_base
      / v_base_unit.conversion_factor_to_base, 6);
    if v_effective_base <= 0 then raise exception 'La cantidad física efectiva es demasiado pequeña.'; end if;
  end if;

  if p_allowed_unit_id is null then
    v_source_kind := 'commercial_unmeasured';
    v_source_unit_id := null;
    v_presentation_id := null;
    v_source_label := btrim(p_commercial_label);
    if v_effective_base is null then
      raise exception 'Indica la cantidad física medida para la presentación comercial sin equivalencia.';
    end if;
    v_factor := round(v_effective_base / p_source_quantity, 9);
    v_new_base_quantity := v_effective_base;
  else
    select * into v_allowed from public.qb_product_allowed_units
     where id = p_allowed_unit_id and product_id = p_product_id
       and usage_context = 'recepcion' and is_active = true;
    if v_allowed.id is null then raise exception 'La unidad comercial no está habilitada para el producto corregido.'; end if;
    if v_allowed.unit_id is not null then
      select * into v_source_unit from public.qb_units
       where id = v_allowed.unit_id and is_active = true;
      if v_source_unit.id is null or v_source_unit.dimension_id <> v_base_unit.dimension_id
        or v_source_unit.conversion_factor_to_base <= 0 then
        raise exception 'La unidad comercial no es compatible con la unidad física base.';
      end if;
      v_source_kind := 'universal_unit';
      v_source_unit_id := v_source_unit.id;
      v_presentation_id := null;
      v_source_label := v_source_unit.name || ' (' || v_source_unit.symbol || ')';
      v_factor := round(v_source_unit.conversion_factor_to_base / v_base_unit.conversion_factor_to_base, 9);
    else
      select * into v_presentation from public.qb_product_presentations
       where id = v_allowed.presentation_id and product_id = p_product_id
         and is_active = true and allow_purchase = true;
      select * into v_source_unit from public.qb_units
       where id = v_presentation.base_unit_id and is_active = true;
      if v_presentation.id is null or v_source_unit.id is null
        or v_source_unit.dimension_id <> v_base_unit.dimension_id
        or v_presentation.conversion_factor_to_base <= 0 then
        raise exception 'La presentación no tiene una conversión física compatible.';
      end if;
      v_source_kind := 'product_presentation';
      v_source_unit_id := null;
      v_presentation_id := v_presentation.id;
      v_source_label := v_presentation.name || ' (' || v_presentation.symbol || ')';
      v_factor := round(v_presentation.conversion_factor_to_base * v_source_unit.conversion_factor_to_base
        / v_base_unit.conversion_factor_to_base, 9);
    end if;
    v_new_base_quantity := coalesce(v_effective_base, round(p_source_quantity * v_factor, 6));
    if v_effective_base is not null then v_factor := round(v_new_base_quantity / p_source_quantity, 9); end if;
  end if;
  if v_new_base_quantity is null or v_new_base_quantity <= 0 or v_factor <= 0 then
    raise exception 'La corrección debe conservar una cantidad física positiva y compatible.';
  end if;
  if v_new_base_quantity <> round(v_new_base_quantity, 3) then
    raise exception 'El inventario admite milésimas en esta operación; ajusta la cantidad física antes de rectificar.';
  end if;
  if p_allowed_unit_id is null and v_source_kind <> 'commercial_unmeasured' then
    raise exception 'La presentación comercial no es válida.';
  end if;

  v_total := round(p_source_quantity * p_unit_cost, 4);
  v_reference_price := p_reference_price;
  v_reference_origin := p_reference_price_origin;
  if v_reference_price is not null then
    select * into v_reference_unit from public.qb_units where id = p_reference_unit_id and is_active = true;
    if v_reference_unit.id is null or v_reference_unit.dimension_id <> v_base_unit.dimension_id
      or v_reference_unit.conversion_factor_to_base <= 0 then
      raise exception 'La unidad referencial debe ser activa y compatible con el producto corregido.';
    end if;
    if v_reference_origin = 'calculated' then
      if v_effective_base is not null or v_source_kind = 'commercial_unmeasured' then
        v_reference_price := round(v_total / v_new_base_quantity
          * v_reference_unit.conversion_factor_to_base / v_base_unit.conversion_factor_to_base, 8);
      else
        v_reference_price := round(p_unit_cost * v_reference_unit.conversion_factor_to_base
          / (v_source_unit.conversion_factor_to_base * (case when v_source_kind = 'product_presentation' then v_presentation.conversion_factor_to_base else 1 end)), 8);
      end if;
    end if;
  end if;

  select movement.* into v_old_receipt_movement
    from public.qb_merchandise_receipt_movements movement
   where movement.line_id = v_line.id
     and movement.receipt_id = v_receipt.id
     and movement.movement_type = 'entrada'
     and movement.movement_role in ('direct_entry', 'purchase_rectification')
   order by movement.created_at desc, movement.id desc
   limit 1 for update;
  if not found then raise exception 'No se encontró el movimiento fuente vigente de la compra.'; end if;
  select inventory.* into v_old_inventory_movement from public.inventory_movements inventory
   where inventory.id = v_old_receipt_movement.inventory_movement_id for update;
  if not found or v_old_inventory_movement.movement_type <> 'entrada'
    or v_old_inventory_movement.product_id <> v_line.product_id then
    raise exception 'El movimiento fuente de la compra no coincide con su producto; requiere revisión manual.';
  end if;
  select lot.* into v_old_lot from public.inventory_lots lot
   where lot.source_receipt_movement_id = v_old_receipt_movement.id for update;
  if not found or v_old_lot.product_id <> v_line.product_id
    or v_old_lot.initial_quantity <> v_line.base_quantity
    or v_old_lot.remaining_quantity <> v_old_lot.initial_quantity
    or v_old_lot.initial_quantity <= 0 then
    raise exception 'QB_PURCHASE_FIFO_DEPENDENCY: el lote ya fue consumido, ajustado o no concilia; no se puede rectificar sin compensar operaciones posteriores.';
  end if;
  if v_old_lot.initial_quantity <> round(v_old_lot.initial_quantity, 3) then
    raise exception 'El lote original excede la precisión de inventario admitida para rectificaciones.';
  end if;
  if exists (select 1 from public.inventory_lot_consumptions consumption where consumption.lot_id = v_old_lot.id)
    or exists (select 1 from public.inventory_lot_writeoffs writeoff where writeoff.lot_id = v_old_lot.id) then
    raise exception 'QB_PURCHASE_FIFO_DEPENDENCY: el lote tiene consumos o bajas posteriores; resuélvelos antes de rectificar.';
  end if;
  if exists (
    select 1 from public.qb_same_day_reconciliation_allocations allocation
     where allocation.source_receipt_movement_id = v_old_receipt_movement.id
  ) then
    raise exception 'QB_PURCHASE_RECONCILIATION_DEPENDENCY: esta compra concilió una entrega; rectificarla podría alterar esa operación.';
  end if;
  if exists (
    select 1 from public.qb_same_day_reconciliation_requests request
     where request.product_id in (v_line.product_id, p_product_id)
       and request.classification = 'pending'
       and request.pending_quantity > request.reconciled_quantity
  ) then
    raise exception 'QB_PURCHASE_RECONCILIATION_PENDING: hay entregas pendientes para este producto; concílialas antes de rectificar.';
  end if;

  if exists (
    select 1 from public.qb_receipt_lines receipt_line
     where receipt_line.warehouse_purchase_line_id = v_line.id
  ) then
    select receipt.status into v_receipt_status
      from public.qb_receipt_lines receipt_line
      join public.qb_receipts receipt on receipt.id = receipt_line.receipt_id
     where receipt_line.warehouse_purchase_line_id = v_line.id
     order by receipt.created_at desc limit 1;
    if v_receipt_status in ('emitido', 'issued') then
      raise exception 'QB_PURCHASE_ISSUED_RECEIPT_DEPENDENCY: hay un recibo emitido con este costo; no se altera. Use el procedimiento autorizado de rectificación de recibos.';
    end if;
    raise exception 'QB_PURCHASE_RECEIPT_DRAFT_DEPENDENCY: hay un borrador de recibo ligado a esta compra; resuélvelo antes de rectificar.';
  end if;

  if v_old_stock < v_old_lot.remaining_quantity then
    raise exception 'QB_PURCHASE_STOCK_DEPENDENCY: el stock actual es menor que el lote sin consumir; revisa los movimientos antes de rectificar.';
  end if;
  v_old_stock_after := v_old_stock - v_old_lot.remaining_quantity;
  if p_product_id = v_line.product_id then
    v_new_stock_after := v_old_stock_after + v_new_base_quantity;
  else
    v_new_stock_after := v_new_stock + v_new_base_quantity;
  end if;
  if v_old_stock_after < 0 or v_new_stock_after < 0 then
    raise exception 'La rectificación dejaría stock negativo; no se aplicaron cambios.';
  end if;

  v_before := jsonb_build_object(
    'product_id', v_line.product_id, 'product_name', v_old_product_name,
    'allowed_unit_id', v_line.allowed_unit_id, 'source_kind', v_line.source_kind,
    'source_unit_id', v_line.source_unit_id, 'presentation_id', v_line.product_presentation_id,
    'commercial_label', v_line.source_label, 'commercial_quantity', v_line.source_quantity,
    'base_unit_id', v_line.base_unit_id, 'base_unit_symbol', v_line.base_unit_symbol,
    'physical_quantity', v_line.base_quantity, 'conversion_factor_to_base', v_line.conversion_factor_to_base,
    'unit_cost', v_line.unit_cost, 'total_cost', v_line.total_cost,
    'reference_unit_id', v_line.reference_unit_id, 'reference_price', v_line.reference_price,
    'reference_price_origin', v_line.reference_price_origin, 'notes', v_line.notes,
    'fifo_lot_id', v_old_lot.id, 'fifo_initial_quantity', v_old_lot.initial_quantity,
    'fifo_remaining_quantity', v_old_lot.remaining_quantity, 'fifo_unit_cost', v_old_lot.unit_cost,
    'stock_before', v_old_stock, 'receipt_movement_id', v_old_receipt_movement.id,
    'inventory_movement_id', v_old_inventory_movement.id,
    'conversion_snapshot_id', v_line.conversion_snapshot_id
  );
  v_after := jsonb_build_object(
    'product_id', p_product_id, 'product_name', v_new_product_name,
    'allowed_unit_id', p_allowed_unit_id, 'source_kind', v_source_kind,
    'source_unit_id', v_source_unit_id, 'presentation_id', v_presentation_id,
    'commercial_label', v_source_label, 'commercial_quantity', p_source_quantity,
    'base_unit_id', v_base_unit.id, 'base_unit_symbol', v_base_unit.symbol,
    'physical_quantity', v_new_base_quantity, 'conversion_factor_to_base', v_factor,
    'unit_cost', p_unit_cost, 'total_cost', v_total,
    'reference_unit_id', case when v_reference_price is null then null else p_reference_unit_id end,
    'reference_price', v_reference_price, 'reference_price_origin', v_reference_origin,
    'notes', nullif(btrim(coalesce(p_notes, '')), ''),
    'fifo_unit_cost', round(v_total / v_new_base_quantity, 8),
    'stock_before_old_product', v_old_stock, 'stock_after_old_product', v_old_stock_after,
    'stock_before_new_product', case when p_product_id = v_line.product_id then v_old_stock_after else v_new_stock end,
    'stock_after_new_product', v_new_stock_after,
    'reversal_movement_id', v_reversal_movement_id,
    'replacement_movement_id', v_replacement_movement_id,
    'replacement_receipt_movement_id', v_replacement_receipt_movement_id,
    'conversion_snapshot_id', v_snapshot_id
  );

  insert into public.qb_warehouse_purchase_rectifications(
    id, receipt_id, line_id, actor_id, reason, idempotency_key, request_fingerprint,
    previous_fifo_lot_id, reversal_movement_id, replacement_movement_id,
    replacement_receipt_movement_id, previous_snapshot, corrected_snapshot
  ) values (
    v_event_id, v_receipt.id, v_line.id, v_user, v_reason, p_idempotency_key, v_fingerprint,
    v_old_lot.id, v_reversal_movement_id, v_replacement_movement_id,
    v_replacement_receipt_movement_id, v_before, v_after
  );
  perform set_config('qb.purchase_rectification_id', v_event_id::text, true);

  insert into public.qb_conversion_snapshots(
    id, source_table, source_id, product_id, dimension_code, source_kind, source_unit_id,
    product_presentation_id, source_label, source_quantity, base_unit_id, base_unit_symbol,
    base_quantity, conversion_factor_to_base, snapshot, created_by
  ) values (
    v_snapshot_id, 'qb_merchandise_receipt_lines', v_line.id, p_product_id, v_dimension_code,
    v_source_kind, v_source_unit_id, v_presentation_id, v_source_label, p_source_quantity,
    v_base_unit.id, v_base_unit.symbol, v_new_base_quantity, v_factor,
    coalesce((select snapshot from public.qb_conversion_snapshots where id = v_line.conversion_snapshot_id), '{}'::jsonb)
      || jsonb_build_object('purchase_rectification_id', v_event_id,
        'previous_snapshot_id', v_line.conversion_snapshot_id, 'reason', v_reason),
    v_user
  );

  update public.qb_merchandise_receipt_lines set
    product_id = p_product_id,
    allowed_unit_id = p_allowed_unit_id,
    source_kind = v_source_kind,
    source_unit_id = v_source_unit_id,
    product_presentation_id = v_presentation_id,
    source_label = v_source_label,
    source_quantity = p_source_quantity,
    base_unit_id = v_base_unit.id,
    base_unit_symbol = v_base_unit.symbol,
    base_quantity = v_new_base_quantity,
    conversion_factor_to_base = v_factor,
    unit_cost = p_unit_cost,
    total_cost = v_total,
    reference_unit_id = case when v_reference_price is null then null else p_reference_unit_id end,
    reference_price = v_reference_price,
    reference_price_origin = v_reference_origin,
    actual_base_quantity_recorded = v_effective_base is not null,
    conversion_snapshot_id = v_snapshot_id,
    notes = nullif(btrim(coalesce(p_notes, '')), ''),
    updated_by = v_user,
    updated_at = now()
  where id = v_line.id;
  perform set_config('qb.purchase_rectification_id', '', true);
  update public.qb_merchandise_receipts set updated_by = v_user, updated_at = now()
   where id = v_receipt.id;

  insert into public.inventory_movements(
    id, product_id, movement_type, quantity, stock_before, stock_after, reason, notes, created_by,
    purchase_rectification_id
  ) values (
    v_reversal_movement_id, v_line.product_id, 'ajuste', v_old_lot.remaining_quantity,
    v_old_stock, v_old_stock_after, 'Rectificación auditada de compra confirmada',
    'Se cierra el lote sustituido. Rectificación ' || v_event_id::text || ': ' || v_reason,
    v_user, v_event_id
  );
  update public.products set stock_current = v_old_stock_after where id = v_line.product_id;

  insert into public.inventory_movements(
    id, product_id, movement_type, quantity, stock_before, stock_after, reason, notes, created_by,
    purchase_rectification_id
  ) values (
    v_replacement_movement_id, p_product_id, 'entrada', v_new_base_quantity,
    case when p_product_id = v_line.product_id then v_old_stock_after else v_new_stock end,
    v_new_stock_after, 'Rectificación auditada de compra confirmada',
    'Reposición de lote FIFO rectificado ' || v_event_id::text || ': ' || v_reason,
    v_user, v_event_id
  );
  update public.products set stock_current = v_new_stock_after where id = p_product_id;

  update public.inventory_lots set remaining_quantity = 0
   where id = v_old_lot.id and remaining_quantity = v_old_lot.initial_quantity;
  if not found then raise exception 'QB_PURCHASE_FIFO_CONFLICT: el lote cambió durante la rectificación.'; end if;
  insert into public.inventory_lot_writeoffs(
    lot_id, detected_delivery_movement_id, quantity, unit_cost, purchase_rectification_id
  ) values (v_old_lot.id, null, v_old_lot.remaining_quantity, v_old_lot.unit_cost, v_event_id);

  insert into public.qb_merchandise_receipt_movements(
    id, receipt_id, line_id, classification_result_id, inventory_movement_id, product_id,
    movement_type, movement_role, movement_quantity, purchase_rectification_id
  ) values (
    v_replacement_receipt_movement_id, v_receipt.id, v_line.id, null, v_replacement_movement_id,
    p_product_id, 'entrada', 'purchase_rectification', v_new_base_quantity, v_event_id
  );

  if not exists (
    select 1 from public.inventory_lots lot
     where lot.source_receipt_movement_id = v_replacement_receipt_movement_id
       and lot.product_id = p_product_id
       and lot.initial_quantity = v_new_base_quantity
       and lot.remaining_quantity = v_new_base_quantity
       and lot.unit_cost = round(v_total / v_new_base_quantity, 8)
  ) then
    raise exception 'QB_PURCHASE_RECTIFICATION_FIFO_LOT_FAILED: no se creó el lote de reemplazo con el costo corregido.';
  end if;

  insert into public.audit_logs(user_id, action, entity_type, entity_id, metadata)
  values (v_user, 'rectify_qb_confirmed_warehouse_purchase', 'qb_merchandise_receipt_line', v_line.id,
    jsonb_build_object('rectification_id', v_event_id, 'receipt_id', v_receipt.id,
      'reason', v_reason, 'previous', v_before, 'corrected', v_after));

  return jsonb_build_object('rectification_id', v_event_id, 'replayed', false,
    'previous_snapshot', v_before, 'corrected_snapshot', v_after,
    'reversal_movement_id', v_reversal_movement_id,
    'replacement_movement_id', v_replacement_movement_id);
end;
$function$;

-- Atomic worksheet creation with an optional physical measurement. The existing
-- RPCs retain their authorization, validation, snapshots and audit events.
create or replace function public.create_qb_measured_warehouse_purchase_draft(
 p_purchase jsonb, p_effective_quantity numeric, p_effective_unit_id uuid
) returns uuid
language plpgsql security definer set search_path=pg_catalog as $$
declare
 receipt uuid; line public.qb_merchandise_receipt_lines%rowtype;
 observed_value numeric; observed_unit uuid; weight_unit public.qb_units%rowtype; weight_snapshot jsonb;

begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','inventario','supervisor'),false) then
  raise exception 'No tienes permiso para registrar compras.' using errcode='42501'; end if;
 if jsonb_typeof(p_purchase) is distinct from 'object' or p_effective_quantity is null or p_effective_unit_id is null then
  raise exception 'Completa la compra y su medición física.'; end if;
 observed_value:=(p_purchase->>'p_observed_weight_value')::numeric;
 observed_unit:=(p_purchase->>'p_observed_weight_unit_id')::uuid;
 if (observed_value is null) <> (observed_unit is null) then raise exception 'Completa el peso documentado y su unidad.'; end if;
 if observed_value is not null then
  if observed_value<=0 or observed_value>999999999 or observed_value::text in ('NaN','Infinity','-Infinity') then raise exception 'Peso documentado inválido.'; end if;
  select u.* into weight_unit from public.qb_units u join public.qb_unit_dimensions d on d.id=u.dimension_id
   where u.id=observed_unit and u.is_active and d.is_active and d.code='peso' and u.conversion_factor_to_base>0;
  if weight_unit.id is null or round(observed_value*weight_unit.conversion_factor_to_base,6)<=0 then raise exception 'El peso documentado requiere una unidad de masa válida.'; end if;
  weight_snapshot:=jsonb_build_object('value',observed_value,'unit_id',observed_unit,'unit_symbol',weight_unit.symbol,
   'factor_to_kg',weight_unit.conversion_factor_to_base,'kilograms',round(observed_value*weight_unit.conversion_factor_to_base,6),
   'recorded_by',auth.uid(),'recorded_at',now(),'purpose','documentary_only');
 end if;
 receipt:=public.create_qb_warehouse_purchase_draft(
  (p_purchase->>'p_receipt_date')::date,(p_purchase->>'p_product_id')::uuid,
  (p_purchase->>'p_allowed_unit_id')::uuid,p_purchase->>'p_source_kind',
  (p_purchase->>'p_source_unit_id')::uuid,(p_purchase->>'p_product_presentation_id')::uuid,
  p_purchase->>'p_source_label',(p_purchase->>'p_source_quantity')::numeric,
  (p_purchase->>'p_base_unit_id')::uuid,p_purchase->>'p_base_unit_symbol',
  (p_purchase->>'p_base_quantity')::numeric,(p_purchase->>'p_conversion_factor')::numeric,
  (p_purchase->>'p_unit_cost')::numeric,(p_purchase->>'p_total_cost')::numeric,
  case when p_purchase->>'p_reference_price_origin'='calculated' then null else (p_purchase->>'p_reference_unit_id')::uuid end,
  case when p_purchase->>'p_reference_price_origin'='calculated' then null else (p_purchase->>'p_reference_price')::numeric end,
  case when p_purchase->>'p_reference_price_origin'='calculated' then null else p_purchase->>'p_reference_price_origin' end,p_purchase->>'p_notes',p_purchase->>'p_dimension_code',
  (coalesce(p_purchase->'p_snapshot','{}'::jsonb)-'warehouse_purchase_observed_weight') ||
   case when weight_snapshot is null then '{}'::jsonb else jsonb_build_object('warehouse_purchase_observed_weight',weight_snapshot) end);
 select * into strict line from public.qb_merchandise_receipt_lines where receipt_id=receipt for update;
 perform public.update_qb_warehouse_purchase_draft(line.id,line.updated_at,line.source_quantity,line.unit_cost,
  line.allowed_unit_id,case when line.source_kind='commercial_unmeasured' then line.source_label else null end,
  (p_purchase->>'p_reference_unit_id')::uuid,(p_purchase->>'p_reference_price')::numeric,
  p_purchase->>'p_reference_price_origin',line.notes,p_effective_quantity,p_effective_unit_id);
 if weight_snapshot is not null then
  insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
  values(auth.uid(),'document_qb_purchase_weight','qb_merchandise_receipt_line',line.id,weight_snapshot);
 end if;
 return receipt;
end $$;
revoke all on function public.create_qb_measured_warehouse_purchase_draft(jsonb,numeric,uuid) from public,anon;
grant execute on function public.create_qb_measured_warehouse_purchase_draft(jsonb,numeric,uuid) to authenticated;

-- Read the documentary snapshot only through the existing operational access projection.
create or replace function public.get_qb_purchase_documented_weights(p_lines uuid[])
returns table(line_id uuid, weight_value numeric, weight_unit_symbol text, weight_kilograms numeric)
language plpgsql stable security definer set search_path=pg_catalog as $$
begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','inventario','supervisor'),false) then
  raise exception 'No tienes permiso para consultar pesos de compra.' using errcode='42501'; end if;
 if cardinality(p_lines)>1000 then raise exception 'Consulta demasiadas compras.'; end if;
 return query select l.id,(s.snapshot->'warehouse_purchase_observed_weight'->>'value')::numeric,
  s.snapshot->'warehouse_purchase_observed_weight'->>'unit_symbol',
  (s.snapshot->'warehouse_purchase_observed_weight'->>'kilograms')::numeric
 from public.qb_merchandise_receipt_lines l
 join public.qb_operational_warehouse_purchases visible on visible.id=l.id
 join public.qb_conversion_snapshots s on s.id=l.conversion_snapshot_id
 where l.id=any(p_lines) and s.snapshot ? 'warehouse_purchase_observed_weight'
 order by l.id;
end $$;
revoke all on function public.get_qb_purchase_documented_weights(uuid[]) from public,anon;
grant execute on function public.get_qb_purchase_documented_weights(uuid[]) to authenticated;
commit;
