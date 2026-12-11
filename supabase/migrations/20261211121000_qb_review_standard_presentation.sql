begin;

-- Narrow correction for an open, fully prepared warehouse line. Preview uses
-- the same locks and validation as apply. No inventory or receipt writes.
create or replace function public.review_qb_standard_presentation(
  p_item_id uuid, p_presentation_id uuid, p_apply boolean default false,
  p_expected jsonb default null, p_reason text default null
) returns jsonb language plpgsql security definer set search_path = pg_catalog as $$
declare
  v_order public.qb_orders%rowtype;
  v_item public.qb_order_items%rowtype;
  v_prep public.qb_order_preparation_items%rowtype;
  v_delivery public.qb_order_delivery_items%rowtype;
  v_presentation public.qb_product_presentations%rowtype;
  v_allowed uuid;
  v_factor numeric;
  v_snapshot uuid;
  v_before jsonb;
  v_preview jsonb;
begin
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador'), false) then
    raise exception 'Se requiere acceso de administrador.' using errcode = '42501';
  end if;

  select o.* into strict v_order from public.qb_orders o
  join public.qb_order_items i on i.order_id = o.id where i.id = p_item_id for update of o;
  if v_order.status not in ('pendiente_preparacion','en_preparacion','preparado')
    or v_order.delivered_at is not null
    or exists (select 1 from public.qb_order_delivery_confirmations where order_id = v_order.id and status = 'confirmado')
    or exists (select 1 from public.qb_order_delivery_movements where order_id = v_order.id)
    or exists (select 1 from public.qb_receipt_lines where order_id = v_order.id) then
    raise exception 'La corrección requiere un pedido abierto sin movimientos ni recibos.';
  end if;

  select * into strict v_item from public.qb_order_items where id = p_item_id for update;
  select * into strict v_prep from public.qb_order_preparation_items where order_item_id = p_item_id for update;
  select * into v_delivery from public.qb_order_delivery_items where order_item_id = p_item_id for update;

  if v_item.order_input_mode <> 'quantity' or v_item.source_kind <> 'universal_unit'
    or not v_item.physical_measurement_required
    or not v_prep.preparation_check or v_prep.actual_quantity is distinct from v_item.requested_quantity
    or upper(trim(v_prep.actual_source_label)) is distinct from upper(trim(v_item.source_label))
    or v_prep.actual_weight_kg is not null or v_prep.actual_weight_value is not null
    or v_delivery.actual_weight_kg is not null or v_delivery.actual_weight_value is not null
    or v_prep.origin_plan_confirmed or v_delivery.source_origin_confirmed
    or greatest(v_prep.planned_pending_base_quantity, v_prep.planned_external_base_quantity,
      v_prep.planned_review_base_quantity, v_delivery.externally_sourced_quantity,
      v_delivery.externally_sourced_base_quantity, v_delivery.pending_incoming_base_quantity,
      v_delivery.external_definitive_base_quantity) > 0
    or (v_delivery.id is not null and (
      upper(trim(v_delivery.source_label)) is distinct from upper(trim(v_item.source_label))
      or v_delivery.delivered_quantity > v_prep.actual_quantity
    )) then
    raise exception 'La línea tiene mediciones o requiere revisar cantidades y origen antes de corregirla.';
  end if;

  select * into strict v_presentation from public.qb_product_presentations
  where id = p_presentation_id and product_id = v_item.product_id and is_active and allow_order
    and upper(trim(symbol)) = upper(trim(v_item.source_label)) and base_unit_id = v_item.base_unit_id
  for share;
  select a.id into strict v_allowed from public.qb_product_allowed_units a
  join public.qb_product_unit_settings s on s.product_id = a.product_id
  join public.qb_units u on u.id = v_presentation.base_unit_id
  where a.product_id = v_item.product_id and a.presentation_id = v_presentation.id
    and a.usage_context = 'pedido' and a.is_active and u.is_active
    and u.id = coalesce(s.base_inventory_unit_id, s.inventory_unit_id, s.base_unit_id)
  for share of a, s, u;
  v_factor := v_presentation.conversion_factor_to_base;

  v_before := jsonb_build_object('order', to_jsonb(v_item),
    'preparation', to_jsonb(v_prep), 'delivery', to_jsonb(v_delivery));
  v_preview := jsonb_build_object(
    'item_id', v_item.id, 'presentation_id', v_presentation.id, 'allowed_unit_id', v_allowed,
    'order_version', v_item.row_version, 'preparation_version', v_prep.row_version,
    'delivery_version', v_delivery.row_version, 'factor', v_factor,
    'commercial_quantity', v_item.requested_quantity, 'commercial_unit', v_item.source_label,
    'inventory_unit', v_item.base_unit_symbol,
    'requested_base', round(v_item.requested_quantity * v_factor, 6),
    'prepared_base', round(v_prep.actual_quantity * v_factor, 6),
    'delivered_base', round(v_delivery.delivered_quantity * v_factor, 6),
    'preparation_check', v_prep.preparation_check, 'delivery_check', v_delivery.delivery_check
  );
  if not coalesce(p_apply, false) then return v_preview; end if;
  if p_expected is distinct from v_preview or coalesce(length(trim(p_reason)), 0) not between 3 and 500 then
    raise exception 'Confirma la vista previa vigente e indica el motivo.';
  end if;

  insert into public.qb_conversion_snapshots(
    source_table, source_id, product_id, dimension_code, source_kind, product_presentation_id,
    source_label, source_quantity, base_unit_id, base_unit_symbol, base_quantity,
    conversion_factor_to_base, snapshot, created_by
  ) values (
    'qb_order_items', v_item.id, v_item.product_id, 'pedido', 'product_presentation', v_presentation.id,
    v_item.source_label, v_item.requested_quantity, v_item.base_unit_id, v_item.base_unit_symbol,
    (v_preview->>'requested_base')::numeric, v_factor, v_preview, auth.uid()
  ) returning id into v_snapshot;

  update public.qb_order_items set source_kind = 'product_presentation', source_unit_id = null,
    product_presentation_id = v_presentation.id, allowed_unit_id = v_allowed,
    base_quantity = (v_preview->>'requested_base')::numeric, conversion_factor_to_base = v_factor,
    conversion_snapshot_id = v_snapshot, physical_measurement_required = false, row_version = row_version + 1
  where id = v_item.id;

  update public.qb_order_preparation_items set requested_base_quantity = (v_preview->>'requested_base')::numeric,
    physical_measurement_required = false, actual_source_kind = 'product_presentation',
    actual_source_unit_id = null, actual_product_presentation_id = v_presentation.id,
    actual_allowed_unit_id = v_allowed, actual_base_unit_id = v_item.base_unit_id,
    actual_base_unit_symbol = v_item.base_unit_symbol, actual_base_quantity = (v_preview->>'prepared_base')::numeric,
    conversion_factor_to_base = v_factor, conversion_snapshot_id = v_snapshot, row_version = row_version + 1
  where id = v_prep.id;

  if v_delivery.id is not null then
    update public.qb_order_delivery_items set physical_measurement_required = false,
      prepared_base_quantity_snapshot = (v_preview->>'prepared_base')::numeric,
      prepared_quantity_snapshot = v_prep.actual_quantity,
      delivered_base_quantity = (v_preview->>'delivered_base')::numeric,
      warehouse_used_base_quantity = (v_preview->>'delivered_base')::numeric,
      origin_review_base_quantity = 0, conversion_factor_to_base = v_factor, row_version = row_version + 1
    where id = v_delivery.id;
  end if;

  insert into public.audit_logs(user_id, action, entity_type, entity_id, metadata)
  values (auth.uid(), 'review_qb_standard_presentation', 'qb_order_item', v_item.id,
    jsonb_build_object('reason', trim(p_reason), 'before', v_before, 'after', v_preview, 'snapshot_id', v_snapshot));
  return v_preview || jsonb_build_object('applied', true);
end;
$$;

revoke all on function public.review_qb_standard_presentation(uuid,uuid,boolean,jsonb,text) from public, anon;
grant execute on function public.review_qb_standard_presentation(uuid,uuid,boolean,jsonb,text) to authenticated;

commit;
