-- Migration #155: Unit balance consolidation (equivalent physical units without
-- merging KG vs UNIDAD), unified audited stock adjustments/mermas/reset-to-zero,
-- same-day purchase reference cost updates for draft receipts, FIFO lot date
-- transparency, and optional cost-unit metadata on manual/FIFO overrides.
--
-- Strictly idempotent. Never modifies historical balances, issued receipts,
-- or existing product tariffs.

begin;

-- ============================================================================
-- 1. Constraint updates (idempotent)
-- ============================================================================

alter table public.qb_receipt_lines
  drop constraint if exists qb_receipt_lines_line_pricing_check;
alter table public.qb_receipt_lines
  add constraint qb_receipt_lines_line_pricing_check check (
    (cost_base_unit_snapshot is null or cost_base_unit_snapshot >= 0)
    and (cost_total_input_precise is null or cost_total_input_precise >= 0)
    and (cost_total_precise is null or cost_total_precise >= 0)
    and (sale_total_precise is null or sale_total_precise >= 0)
    and (
      cost_source is null
      or cost_source = any (array[
        'manual'::text,
        'purchase_snapshot'::text,
        'fifo'::text,
        'configured_rule'::text,
        'purchase_reference'::text
      ])
    )
  );

alter table public.qb_receipt_events
  drop constraint if exists qb_receipt_events_type_check;
alter table public.qb_receipt_events
  add constraint qb_receipt_events_type_check check (
    event_type = any (array[
      'creado'::text,
      'lineas_editadas'::text,
      'precio_base_actualizado'::text,
      'emitido'::text,
      'anulado'::text,
      'reemplazado'::text,
      'control_actualizado'::text,
      'costos_compra_actualizados'::text,
      'costo_fifo_corregido_manualmente'::text,
      'costos_actualizados_compra_mismo_dia'::text
    ])
  );

alter table public.inventory_lots
  drop constraint if exists inventory_lots_source_provenance_check;
alter table public.inventory_lots
  add constraint inventory_lots_source_provenance_check check (
    (
      source_inventory_adjustment_id is null
      and (
        (source_receipt_movement_id is not null and source_delivery_compensation_id is null and source_delivery_undo_consumption_id is null)
        or (source_receipt_movement_id is null and source_delivery_compensation_id is not null)
      )
    )
    or (
      source_inventory_adjustment_id is not null
      and source_receipt_movement_id is null
      and source_delivery_compensation_id is null
      and source_delivery_undo_consumption_id is null
    )
  );

-- ============================================================================
-- 2. Canonical physical unit & weight factor helpers
-- ============================================================================

create or replace function private.qb_canonical_physical_unit_id(p_unit_id uuid)
returns uuid
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select coalesce(
    private.qb_physical_inventory_base(p_unit_id),
    (
      select target.id
      from public.qb_units u
      join public.qb_unit_dimensions d on d.id = u.dimension_id
      join public.qb_unit_dimensions td on td.is_active and td.code = case
        when upper(trim(u.symbol)) in (
          'KG', 'KILO', 'KILOGRAMO', 'KILOGRAMOS',
          'LIBRA', 'LIBRAS', 'LB', 'LBS',
          'ARROBA', 'ARROBAS', '@',
          'CUARTILLA', 'CUARTILLAS',
          'QUINTAL', 'QUINTALES', 'QQ',
          'G', 'GR', 'GRAMO', 'GRAMOS',
          'OZ', 'ONZA', 'ONZAS'
        ) then 'peso'
        when upper(trim(u.symbol)) in ('UNIDAD', 'UND', 'UNID') then 'unidad'
        when upper(trim(u.symbol)) in ('LITRO', 'L', 'LT', 'LTS') then 'volumen'
        else null
      end
      join public.qb_units target on target.dimension_id = td.id and target.is_active and target.code = case td.code
        when 'peso' then 'kg'
        when 'unidad' then 'unidad'
        when 'volumen' then 'litro'
      end
      where u.id = p_unit_id
        and d.code = 'legacy_dump'
      limit 1
    )
  );
$$;
revoke all on function private.qb_canonical_physical_unit_id(uuid) from public, anon, authenticated;

create or replace function private.qb_weight_factor_to_kg(p_unit_id uuid)
returns numeric
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select coalesce(
    (
      select u.conversion_factor_to_base
      from public.qb_units u
      join public.qb_unit_dimensions d on d.id = u.dimension_id
      where u.id = p_unit_id
        and u.is_active
        and d.is_active
        and d.code = 'peso'
        and u.conversion_factor_to_base > 0
      limit 1
    ),
    (
      select canonical.conversion_factor_to_base
      from public.qb_units u
      join public.qb_unit_dimensions d on d.id = u.dimension_id
      join public.qb_unit_dimensions pd on pd.is_active and pd.code = 'peso'
      join public.qb_units canonical on canonical.dimension_id = pd.id
        and canonical.is_active
        and canonical.conversion_factor_to_base > 0
        and canonical.code = case upper(trim(u.symbol))
          when 'KG' then 'kg'
          when 'KILO' then 'kg'
          when 'KILOGRAMO' then 'kg'
          when 'KILOGRAMOS' then 'kg'
          when 'LIBRA' then 'libra'
          when 'LIBRAS' then 'libra'
          when 'LB' then 'libra'
          when 'LBS' then 'libra'
          when 'ARROBA' then 'arroba'
          when 'ARROBAS' then 'arroba'
          when '@' then 'arroba'
          when 'CUARTILLA' then 'cuartilla'
          when 'CUARTILLAS' then 'cuartilla'
          when 'QUINTAL' then 'quintal'
          when 'QUINTALES' then 'quintal'
          when 'QQ' then 'quintal'
          when 'GR' then 'g'
          when 'G' then 'g'
          when 'GRAMO' then 'g'
          when 'GRAMOS' then 'g'
          when 'OZ' then 'oz'
          when 'ONZA' then 'oz'
          when 'ONZAS' then 'oz'
          else null
        end
      where u.id = p_unit_id
        and d.code = 'legacy_dump'
      limit 1
    )
  );
$$;
revoke all on function private.qb_weight_factor_to_kg(uuid) from public, anon, authenticated;

-- Returns how many units of p_to_unit_id equal 1 unit of p_from_unit_id.
-- Uses configured qb_units factors for weight (preserving CUARTILLA = 2.7).
-- Returns NULL when units belong to incompatible physical dimensions (e.g. KG vs UNIDAD).
create or replace function private.qb_physical_qty_factor(p_from_unit_id uuid, p_to_unit_id uuid)
returns numeric
language plpgsql
stable
security definer
set search_path = pg_catalog
as $$
declare
  v_from_kg numeric;
  v_to_kg numeric;
  v_from_canon uuid;
  v_to_canon uuid;
begin
  if p_from_unit_id is null or p_to_unit_id is null then
    return null;
  end if;
  if p_from_unit_id = p_to_unit_id then
    return 1::numeric;
  end if;

  v_from_kg := private.qb_weight_factor_to_kg(p_from_unit_id);
  v_to_kg := private.qb_weight_factor_to_kg(p_to_unit_id);
  if v_from_kg is not null and v_from_kg > 0 and v_to_kg is not null and v_to_kg > 0 then
    return v_from_kg / v_to_kg;
  end if;

  if v_from_kg is null and v_to_kg is null then
    v_from_canon := private.qb_canonical_physical_unit_id(p_from_unit_id);
    v_to_canon := private.qb_canonical_physical_unit_id(p_to_unit_id);
    if v_from_canon is not null and v_to_canon is not null and v_from_canon = v_to_canon then
      return 1::numeric;
    end if;
  end if;

  return null;
end;
$$;
revoke all on function private.qb_physical_qty_factor(uuid, uuid) from public, anon, authenticated;

create or replace function private.qb_consolidated_original_stock(p_product_id uuid)
returns numeric
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select round(
    coalesce(p.stock_current, 0)::numeric
    + coalesce((
      select sum(
        l.remaining_quantity
        * private.qb_physical_qty_factor(
            l.physical_inventory_unit_id,
            coalesce(s.base_inventory_unit_id, s.inventory_unit_id, s.base_unit_id)
          )
      )
      from public.inventory_lots l
      where l.product_id = p.id
        and l.physical_inventory_unit_id is not null
        and private.qb_physical_qty_factor(
              l.physical_inventory_unit_id,
              coalesce(s.base_inventory_unit_id, s.inventory_unit_id, s.base_unit_id)
            ) is not null
    ), 0)::numeric,
    6
  )
  from public.products p
  left join public.qb_product_unit_settings s on s.product_id = p.id
  where p.id = p_product_id;
$$;
revoke all on function private.qb_consolidated_original_stock(uuid) from public, anon, authenticated;

-- ============================================================================
-- 3. Consolidated balance reads (visual consolidation, never merging KG vs UNIDAD)
-- ============================================================================

create or replace function public.get_qb_physical_inventory_balances(p_products uuid[])
returns table(product_id uuid, unit_id uuid, unit_symbol text, quantity numeric, basis text)
language plpgsql
stable
security definer
set search_path = pg_catalog
as $$
begin
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin', 'administrador', 'inventario', 'supervisor'), false) then
    raise exception 'No tienes permiso para consultar inventario.' using errcode = '42501';
  end if;
  if cardinality(p_products) > 1000 then
    raise exception 'Demasiados productos.';
  end if;

  return query
  with original_units as (
    select
      p.id as prod_id,
      coalesce(s.base_inventory_unit_id, s.inventory_unit_id, s.base_unit_id) as orig_unit_id,
      u.symbol as orig_symbol,
      p.stock_current::numeric as orig_stock
    from public.products p
    join public.qb_product_unit_settings s on s.product_id = p.id
    join public.qb_units u on u.id = coalesce(s.base_inventory_unit_id, s.inventory_unit_id, s.base_unit_id)
    where p.id = any(p_products)
  ),
  equiv_lots as (
    select
      l.product_id as prod_id,
      sum(l.remaining_quantity * private.qb_physical_qty_factor(l.physical_inventory_unit_id, ou.orig_unit_id))::numeric as equiv_qty
    from public.inventory_lots l
    join original_units ou on ou.prod_id = l.product_id
    where l.physical_inventory_unit_id is not null
      and private.qb_physical_qty_factor(l.physical_inventory_unit_id, ou.orig_unit_id) is not null
    group by l.product_id
  )
  select
    ou.prod_id,
    ou.orig_unit_id,
    ou.orig_symbol,
    round(ou.orig_stock + coalesce(el.equiv_qty, 0), 6),
    'original'::text
  from original_units ou
  left join equiv_lots el on el.prod_id = ou.prod_id

  union all

  select
    l.product_id,
    l.physical_inventory_unit_id,
    u.symbol,
    sum(l.remaining_quantity)::numeric,
    'physical_lots'::text
  from public.inventory_lots l
  join public.qb_units u on u.id = l.physical_inventory_unit_id
  left join original_units ou on ou.prod_id = l.product_id
  where l.product_id = any(p_products)
    and l.physical_inventory_unit_id is not null
    and (ou.orig_unit_id is null or private.qb_physical_qty_factor(l.physical_inventory_unit_id, ou.orig_unit_id) is null)
  group by l.product_id, l.physical_inventory_unit_id, u.symbol;
end;
$$;
revoke all on function public.get_qb_physical_inventory_balances(uuid[]) from public, anon;
grant execute on function public.get_qb_physical_inventory_balances(uuid[]) to authenticated;

create or replace function public.get_qb_matrix_physical_bases(p_items uuid[])
returns table(order_item_id uuid, unit_id uuid, quantity numeric)
language plpgsql
stable
security definer
set search_path = pg_catalog
as $$
begin
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin', 'administrador', 'inventario', 'supervisor', 'entregador'), false) then
    raise exception 'No tienes permiso para consultar la operación.' using errcode = '42501';
  end if;
  if cardinality(p_items) > 2000 then
    raise exception 'Demasiadas líneas.';
  end if;

  return query
  select
    oi.id,
    oi.physical_inventory_unit_id,
    case
      when public.current_user_role() = 'entregador' then null::numeric
      when private.qb_physical_qty_factor(
             coalesce(s.base_inventory_unit_id, s.inventory_unit_id, s.base_unit_id),
             oi.physical_inventory_unit_id
           ) is not null
        then round(
          private.qb_consolidated_original_stock(oi.product_id)
          * private.qb_physical_qty_factor(
              coalesce(s.base_inventory_unit_id, s.inventory_unit_id, s.base_unit_id),
              oi.physical_inventory_unit_id
            ),
          6
        )
      else private.qb_physical_stock(oi.product_id, oi.physical_inventory_unit_id)
    end
  from public.qb_order_items oi
  join public.qb_operational_order_items visible on visible.id = oi.id
  left join public.qb_product_unit_settings s on s.product_id = oi.product_id
  where oi.id = any(p_items)
    and oi.physical_inventory_unit_id is not null;
end;
$$;
revoke all on function public.get_qb_matrix_physical_bases(uuid[]) from public, anon;
grant execute on function public.get_qb_matrix_physical_bases(uuid[]) to authenticated;

-- ============================================================================
-- 4. Same-day purchase reference cost & draft receipt refresh
-- ============================================================================

create or replace function private.resolve_same_day_purchase_reference_cost(
  p_product_id uuid,
  p_target_unit_id uuid,
  p_delivered_qty numeric,
  p_actual_weight_kg numeric,
  p_date_a date,
  p_date_b date
)
returns table(
  purchase_line_id uuid,
  cost_base_unit numeric,
  cost_total_input numeric,
  cost_basis text,
  cost_rate numeric,
  cost_ref_unit_id uuid,
  cost_ref_unit_symbol text,
  cost_ref_factor_to_kg numeric,
  cost_quantity numeric,
  purchase_date date,
  purchase_label text,
  purchase_total_cost numeric,
  purchase_base_qty numeric,
  purchase_base_symbol text
)
language plpgsql
stable
security definer
set search_path = pg_catalog
as $$
declare
  v_kg_unit_id uuid;
  v_rec record;
  v_purchase_kg numeric;
  v_factor numeric;
  v_cost_per_purchase_unit numeric;
  v_cost_per_target numeric;
  v_cost_per_kg numeric;
  v_cost_total numeric;
begin
  if p_product_id is null or coalesce(p_delivered_qty, 0) <= 0 then
    return;
  end if;

  select u.id into v_kg_unit_id
  from public.qb_units u
  join public.qb_unit_dimensions d on d.id = u.dimension_id
  where d.code = 'peso' and u.code = 'kg' and u.is_active
  limit 1;

  for v_rec in
    select
      ml.id as line_id,
      mr.receipt_date,
      ml.source_label,
      ml.base_unit_id,
      ml.base_unit_symbol,
      ml.base_quantity,
      ml.total_cost,
      mr.confirmed_at
    from public.qb_merchandise_receipt_lines ml
    join public.qb_merchandise_receipts mr on mr.id = ml.receipt_id
    where ml.product_id = p_product_id
      and mr.status = 'confirmado'
      and not coalesce(ml.requires_classification, false)
      and ml.base_quantity > 0
      and ml.total_cost is not null
      and ml.total_cost > 0
      and (
        (p_date_a is not null and (mr.receipt_date = p_date_a or (mr.confirmed_at at time zone 'America/La_Paz')::date = p_date_a))
        or (p_date_b is not null and (mr.receipt_date = p_date_b or (mr.confirmed_at at time zone 'America/La_Paz')::date = p_date_b))
      )
    order by mr.confirmed_at desc nulls last, ml.created_at desc, ml.id desc
  loop
    v_purchase_kg := private.qb_weight_factor_to_kg(v_rec.base_unit_id);
    v_cost_per_purchase_unit := v_rec.total_cost / v_rec.base_quantity;
    v_factor := private.qb_physical_qty_factor(v_rec.base_unit_id, p_target_unit_id);

    -- Case A: Same physical unit or convertible units (KG, LIBRA, ARROBA, CUARTILLA, etc.)
    -- v_factor = target units per 1 purchase unit, so cost per target = cost per purchase / v_factor.
    if v_factor is not null and v_factor > 0 then
      v_cost_per_target := round(v_cost_per_purchase_unit / v_factor, 8);
      v_cost_total := round(p_delivered_qty * v_cost_per_target, 8);
      return query select
        v_rec.line_id,
        v_cost_per_target,
        v_cost_total,
        'commercial_unit'::text,
        v_cost_per_target,
        null::uuid,
        coalesce((select symbol from public.qb_units where id = p_target_unit_id), v_rec.base_unit_symbol),
        null::numeric,
        p_delivered_qty,
        v_rec.receipt_date,
        v_rec.source_label,
        v_rec.total_cost,
        v_rec.base_quantity,
        v_rec.base_unit_symbol;
      return;
    end if;

    -- Case B: Purchase by weight (e.g. 1 CAJA = 20 KG = Bs 100) and delivery in non-weight
    -- unit (e.g. UNIDAD) with documented actual_weight_kg > 0.
    if v_purchase_kg is not null and v_purchase_kg > 0 and coalesce(p_actual_weight_kg, 0) > 0 and v_kg_unit_id is not null then
      v_cost_per_kg := round(v_cost_per_purchase_unit / v_purchase_kg, 8);
      v_cost_total := round(p_actual_weight_kg * v_cost_per_kg, 8);
      return query select
        v_rec.line_id,
        round(v_cost_total / p_delivered_qty, 8),
        v_cost_total,
        'actual_weight'::text,
        v_cost_per_kg,
        v_kg_unit_id,
        'KG'::text,
        1::numeric,
        p_actual_weight_kg,
        v_rec.receipt_date,
        v_rec.source_label,
        v_rec.total_cost,
        v_rec.base_quantity,
        v_rec.base_unit_symbol;
      return;
    end if;
  end loop;
end;
$$;
revoke all on function private.resolve_same_day_purchase_reference_cost(uuid, uuid, numeric, numeric, date, date) from public, anon, authenticated;

create or replace function private.refresh_qb_draft_receipt_line_cost(p_line_id uuid)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_line public.qb_receipt_lines%rowtype;
  v_receipt public.qb_receipts%rowtype;
  v_delivery public.qb_order_delivery_movements%rowtype;
  v_delivery_item public.qb_order_delivery_items%rowtype;
  v_order public.qb_orders%rowtype;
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
  v_ref record;
  v_date_delivery date;
  v_date_op date;
begin
  select * into v_line from public.qb_receipt_lines where id = p_line_id for update;
  if not found or coalesce(v_line.delivered_base_quantity, 0) <= 0 then
    return false;
  end if;

  select * into v_receipt from public.qb_receipts where id = v_line.receipt_id for update;
  if not found or v_receipt.status <> 'borrador' or v_receipt.pricing_mode <> 'line_cost_markup' then
    return false;
  end if;

  -- Never overwrite manual overrides or confirmed FIFO costs.
  if v_line.cost_source in ('manual', 'fifo') then
    return false;
  end if;
  if v_line.cost_source is not null and v_line.cost_source <> 'purchase_reference' then
    return false;
  end if;

  -- Priority 1: Check for complete, known FIFO consumption on the latest delivery.
  if v_line.preparation_item_id is not null then
    select * into v_delivery
    from public.qb_order_delivery_movements movement
    where movement.preparation_item_id = v_line.preparation_item_id
    order by movement.confirmation_version desc nulls last, movement.delivered_at desc, movement.id desc
    limit 1;
  end if;

  if v_delivery.id is not null then
    select * into v_delivery_item
    from public.qb_order_delivery_items item
    where item.id = v_delivery.delivery_item_id;

    select coalesce(req.reconciled_quantity, 0) into v_reconciled_qty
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

    if v_expected_fifo_qty > 0 and v_unreconciled_external <= 0.000001 then
      select
        coalesce(sum(c.quantity_consumed), 0),
        coalesce(
          sum(round(c.quantity_consumed * coalesce(c.unit_cost, lot.unit_cost), 8))
          filter (
            where c.cost_status = 'known'
              and c.total_cost is not null
              and coalesce(c.unit_cost, lot.unit_cost) is not null
              and (coalesce(c.unit_cost, lot.unit_cost) > 0 or (coalesce(c.unit_cost, lot.unit_cost) = 0 and c.physical_inventory_unit_id is not null))
          ),
          0
        ),
        count(*) filter (
          where c.cost_status <> 'known'
            or c.total_cost is null
            or coalesce(c.unit_cost, lot.unit_cost) is null
            or (coalesce(c.unit_cost, lot.unit_cost) < 0 or (coalesce(c.unit_cost, lot.unit_cost) = 0 and c.physical_inventory_unit_id is null))
        )
      into v_consumed_qty, v_fifo_total_cost, v_unknown_count
      from public.inventory_lot_consumptions c
      left join public.inventory_lots lot on lot.id = c.lot_id
      where c.delivery_movement_id = v_delivery.id;

      if v_unknown_count = 0
         and abs(v_consumed_qty - v_expected_fifo_qty) <= 0.000001
         and v_fifo_total_cost >= 0 then
        select pl.id, pl.reference_unit_id, pl.reference_price
        into v_last_purchase_line_id, v_ref_unit_id, v_ref_price
        from public.inventory_lot_consumptions c
        join public.inventory_lots lot on lot.id = c.lot_id
        join public.qb_merchandise_receipt_movements rm on rm.id = lot.source_receipt_movement_id
        join public.qb_merchandise_receipt_lines pl on pl.id = rm.line_id
        where c.delivery_movement_id = v_delivery.id
        order by lot.received_at desc, c.created_at desc, c.id desc
        limit 1;

        perform set_config('qb.line_pricing_write', 'enabled', true);
        update public.qb_receipt_lines set
          cost_total_input_precise = round(v_fifo_total_cost, 8),
          cost_base_unit_snapshot = round(v_fifo_total_cost / v_line.delivered_base_quantity, 8),
          cost_source = 'fifo',
          cost_calculation_status = 'ready',
          cost_rule_id = null,
          cost_basis_snapshot = null,
          cost_rate_snapshot = null,
          cost_reference_unit_id_snapshot = null,
          cost_reference_unit_symbol_snapshot = null,
          cost_reference_factor_to_kg_snapshot = null,
          cost_quantity_snapshot = null,
          cost_rule_snapshot = null,
          sale_price_independent_snapshot = false,
          receipt_cost_saved_at = clock_timestamp(),
          warehouse_purchase_line_id = v_last_purchase_line_id,
          purchase_cost_reference_unit_id = v_ref_unit_id,
          purchase_cost_reference_value = v_ref_price
        where id = v_line.id;
        return true;
      end if;
    end if;
  end if;

  -- Priority 2: Same-day confirmed purchase reference (does NOT create FIFO or move stock).
  -- Never invent cost when a warehouse delivery consumed an explicitly unknown historical lot.
  if v_line.cost_source is null
     and v_unknown_count = 0
     and (v_delivery.id is null or v_unreconciled_external > 0.000001 or v_expected_fifo_qty <= 0) then
    select * into v_order from public.qb_orders where id = v_line.order_id;
    v_date_delivery := case
      when v_delivery.delivered_at is not null then (v_delivery.delivered_at at time zone 'America/La_Paz')::date
      when v_order.delivered_at is not null then (v_order.delivered_at at time zone 'America/La_Paz')::date
      else v_receipt.period_end
    end;
    v_date_op := v_order.operational_date;

    select * into v_ref
    from private.resolve_same_day_purchase_reference_cost(
      v_line.product_id,
      v_line.base_unit_id,
      v_line.delivered_base_quantity,
      v_line.actual_weight_kg,
      v_date_delivery,
      v_date_op
    );

    if v_ref.purchase_line_id is not null then
      perform set_config('qb.line_pricing_write', 'enabled', true);
      update public.qb_receipt_lines set
        cost_total_input_precise = v_ref.cost_total_input,
        cost_base_unit_snapshot = v_ref.cost_base_unit,
        cost_source = 'purchase_reference',
        cost_calculation_status = 'ready',
        cost_rule_id = null,
        cost_basis_snapshot = v_ref.cost_basis,
        cost_rate_snapshot = v_ref.cost_rate,
        cost_reference_unit_id_snapshot = v_ref.cost_ref_unit_id,
        cost_reference_unit_symbol_snapshot = v_ref.cost_ref_unit_symbol,
        cost_reference_factor_to_kg_snapshot = v_ref.cost_ref_factor_to_kg,
        cost_quantity_snapshot = v_ref.cost_quantity,
        cost_rule_snapshot = jsonb_build_object(
          'kind', 'same_day_purchase_reference',
          'purchase_line_id', v_ref.purchase_line_id,
          'purchase_date', v_ref.purchase_date,
          'purchase_label', v_ref.purchase_label,
          'purchase_total_cost', v_ref.purchase_total_cost,
          'purchase_base_quantity', v_ref.purchase_base_qty,
          'purchase_base_symbol', v_ref.purchase_base_symbol
        ),
        sale_price_independent_snapshot = false,
        receipt_cost_saved_at = clock_timestamp(),
        warehouse_purchase_line_id = v_ref.purchase_line_id
      where id = v_line.id;
      return true;
    end if;
  end if;

  return false;
end;
$$;
revoke all on function private.refresh_qb_draft_receipt_line_cost(uuid) from public, anon, authenticated;

create or replace function private.refresh_qb_draft_receipts_for_product_date(
  p_product_id uuid,
  p_date date
)
returns integer
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_receipt_id uuid;
  v_line record;
  v_updated integer := 0;
  v_touched_receipts uuid[] := array[]::uuid[];
begin
  if p_product_id is null or p_date is null then
    return 0;
  end if;

  for v_line in
    select l.id, l.receipt_id
    from public.qb_receipt_lines l
    join public.qb_receipts r on r.id = l.receipt_id
    join public.qb_orders o on o.id = l.order_id
    left join lateral (
      select m.delivered_at
      from public.qb_order_delivery_movements m
      where m.preparation_item_id = l.preparation_item_id
      order by m.confirmation_version desc nulls last, m.delivered_at desc, m.id desc
      limit 1
    ) dm on true
    where r.status = 'borrador'
      and r.pricing_mode = 'line_cost_markup'
      and l.product_id = p_product_id
      and (l.cost_source is null or l.cost_source = 'purchase_reference')
      and (
        o.operational_date = p_date
        or (coalesce(dm.delivered_at, o.delivered_at) at time zone 'America/La_Paz')::date = p_date
        or r.period_start = p_date
        or r.period_end = p_date
      )
  loop
    if private.refresh_qb_draft_receipt_line_cost(v_line.id) then
      v_updated := v_updated + 1;
      if not (v_line.receipt_id = any(v_touched_receipts)) then
        v_touched_receipts := array_append(v_touched_receipts, v_line.receipt_id);
      end if;
    end if;
  end loop;

  foreach v_receipt_id in array v_touched_receipts loop
    perform public.recalculate_qb_receipt_totals(v_receipt_id);
    insert into public.qb_receipt_events(receipt_id, event_type, metadata, created_by)
    values (
      v_receipt_id,
      'costos_actualizados_compra_mismo_dia',
      jsonb_build_object('product_id', p_product_id, 'date', p_date, 'trigger', 'purchase_confirmation'),
      auth.uid()
    );
  end loop;

  return v_updated;
end;
$$;
revoke all on function private.refresh_qb_draft_receipts_for_product_date(uuid, date) from public, anon, authenticated;

create or replace function public.refresh_qb_draft_receipt_costs(p_receipt_id uuid)
returns integer
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_receipt public.qb_receipts%rowtype;
  v_line record;
  v_updated integer := 0;
begin
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin', 'administrador'), false) then
    raise exception 'Solo Administración puede actualizar costos de recibos.' using errcode = '42501';
  end if;

  select * into v_receipt from public.qb_receipts where id = p_receipt_id for update;
  if not found or v_receipt.status <> 'borrador' or v_receipt.pricing_mode <> 'line_cost_markup' then
    raise exception 'Solo se pueden actualizar costos en recibos borrador.';
  end if;

  for v_line in
    select id
    from public.qb_receipt_lines
    where receipt_id = p_receipt_id
      and (cost_source is null or cost_source = 'purchase_reference')
    order by created_at, id
  loop
    if private.refresh_qb_draft_receipt_line_cost(v_line.id) then
      v_updated := v_updated + 1;
    end if;
  end loop;

  if v_updated > 0 then
    perform public.recalculate_qb_receipt_totals(p_receipt_id);
    insert into public.qb_receipt_events(receipt_id, event_type, metadata, created_by)
    values (
      p_receipt_id,
      'costos_actualizados_compra_mismo_dia',
      jsonb_build_object('updated_lines', v_updated, 'trigger', 'manual_refresh'),
      auth.uid()
    );
  end if;

  return v_updated;
end;
$$;
revoke all on function public.refresh_qb_draft_receipt_costs(uuid) from public, anon;
grant execute on function public.refresh_qb_draft_receipt_costs(uuid) to authenticated;

-- ============================================================================
-- 5. Keep future physical purchases in equivalent original unit pool
-- ============================================================================

create or replace function public.save_qb_physical_warehouse_purchase(
  p_line_id uuid,
  p_expected_updated_at timestamp with time zone,
  p_purchase jsonb,
  p_quantity numeric,
  p_unit_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  actor uuid := auth.uid();
  product uuid := (p_purchase ->> 'product_id')::uuid;
  base uuid;
  chosen public.qb_units%rowtype;
  target public.qb_units%rowtype;
  line public.qb_merchandise_receipt_lines%rowtype;
  receipt uuid;
  snapshot uuid;
  independent uuid;
  original_base uuid;
  v_factor_base_to_orig numeric;
  line_base_unit_id uuid;
  line_base_unit_symbol text;
  commercial numeric := (p_purchase ->> 'quantity')::numeric;
  price numeric := (p_purchase ->> 'unit_cost')::numeric;
  total numeric;
  physical_in_target numeric;
  physical numeric;
  label text := trim(p_purchase ->> 'label');
  ref uuid := (p_purchase ->> 'reference_unit_id')::uuid;
  refprice numeric := (p_purchase ->> 'reference_price')::numeric;
  origin text := p_purchase ->> 'reference_price_origin';
  proof jsonb;
  before_data jsonb;
begin
  if actor is null or not coalesce(public.current_user_role() in ('admin', 'administrador', 'inventario', 'supervisor'), false) then
    raise exception 'No tienes permiso para registrar compras.' using errcode = '42501';
  end if;
  if not exists(select 1 from public.products p join public.qb_product_unit_settings s on s.product_id = p.id where p.id = product and p.is_active and s.is_qb_active) then
    raise exception 'Producto no disponible.';
  end if;

  select coalesce(base_inventory_unit_id, inventory_unit_id, base_unit_id)
    into original_base
    from public.qb_product_unit_settings
   where product_id = product;

  base := private.qb_physical_inventory_base(p_unit_id);
  if base is null or p_quantity is null or p_quantity <= 0 or p_quantity > 999999999 or p_quantity::text in ('NaN', 'Infinity', '-Infinity') then
    raise exception 'Selecciona una cantidad y unidad física válidas.';
  end if;
  if commercial is null or commercial <= 0 or commercial > 999999999 or commercial::text in ('NaN', 'Infinity', '-Infinity')
     or price is null or price < 0 or price > 999999999 or price <> round(price, 4) or price::text in ('NaN', 'Infinity', '-Infinity')
     or label is null or length(label) not between 1 and 120 or length(coalesce(p_purchase ->> 'notes', '')) > 2000 then
    raise exception 'Revisa cantidad, precio y presentación comercial.';
  end if;

  select * into chosen from public.qb_units where id = p_unit_id;
  select * into target from public.qb_units where id = base;
  physical_in_target := round(p_quantity * chosen.conversion_factor_to_base / target.conversion_factor_to_base, 6);
  total := round(commercial * price, 4);

  -- Key fix: treat physically convertible units (e.g. legacy_1 KG / LIBRA / ARROBA / CUARTILLA <-> peso/kg)
  -- as the SAME inventory pool, converting quantity to original_base using the exact factor,
  -- while keeping genuinely distinct dimensions (KG vs UNIDAD) separate.
  v_factor_base_to_orig := private.qb_physical_qty_factor(base, original_base);
  if base = original_base or v_factor_base_to_orig is not null then
    independent := null;
    line_base_unit_id := original_base;
    select symbol into line_base_unit_symbol from public.qb_units where id = original_base;
    physical := round(physical_in_target * coalesce(v_factor_base_to_orig, 1), 6);
  else
    independent := base;
    line_base_unit_id := base;
    line_base_unit_symbol := target.symbol;
    physical := physical_in_target;
  end if;

  if physical <= 0 or physical_in_target <= 0 then
    raise exception 'Cantidad física demasiado pequeña.';
  end if;
  if exists(select 1 from public.products where id = product and coalesce(is_qb_loss_product, false)) then
    raise exception 'No se puede cargar inventario de un producto de merma.';
  end if;
  if independent is not null and exists(select 1 from public.products p join public.qb_product_unit_settings s on s.product_id = p.id where p.id = product and (coalesce(p.requires_classification, false) or coalesce(s.is_classifiable, false))) then
    raise exception 'Este producto requiere la recepción clasificada de Ingresos; no admite un ingreso directo en otra unidad.';
  end if;
  if ref is not null and not exists(select 1 from public.qb_units where id = ref and is_active and dimension_id = target.dimension_id and conversion_factor_to_base > 0) then
    raise exception 'Unidad referencial incompatible.';
  end if;
  if (ref is null) <> (refprice is null) or (refprice is null) <> (origin is null) then
    raise exception 'Referencia incompleta.';
  end if;
  if p_purchase ->> 'date' is null or label ~ '[[:cntrl:]]' then
    raise exception 'Fecha o presentación inválida.';
  end if;
  if refprice is not null and (ref is null or origin not in ('manual', 'calculated') or refprice < 0 or refprice > 999999 or refprice::text in ('NaN', 'Infinity', '-Infinity')) then
    raise exception 'Referencia inválida.';
  end if;
  if origin = 'calculated' then
    select round(total / physical_in_target * conversion_factor_to_base / target.conversion_factor_to_base, 8) into refprice from public.qb_units where id = ref;
  end if;

  proof := jsonb_build_object(
    'physical_inventory_unit_id', base,
    'actual_quantity', p_quantity,
    'actual_unit_id', p_unit_id,
    'actual_unit_symbol', chosen.symbol,
    'factor_to_base', chosen.conversion_factor_to_base / target.conversion_factor_to_base,
    'physical_target_quantity', physical_in_target,
    'conversion_to_original_factor', coalesce(v_factor_base_to_orig, 1),
    'base_quantity', physical,
    'commercial_quantity', commercial,
    'commercial_unit', label,
    'inventory_basis', case when independent is null then 'original' else 'independent_physical_lots' end
  );

  if p_line_id is null then
    insert into public.qb_merchandise_receipts(receipt_date, created_by, updated_by)
    values((p_purchase ->> 'date')::date, actor, actor)
    returning id into receipt;

    insert into public.qb_merchandise_receipt_lines(
      receipt_id, product_id, source_kind, source_label, source_quantity,
      base_unit_id, base_unit_symbol, base_quantity, conversion_factor_to_base,
      unit_cost, total_cost, reference_unit_id, reference_price, reference_price_origin,
      notes, is_warehouse_purchase, actual_base_quantity_recorded, requires_classification,
      physical_inventory_unit_id
    ) values (
      receipt, product, 'commercial_unmeasured', label, commercial,
      line_base_unit_id, coalesce(line_base_unit_symbol, target.symbol), physical, round(physical / commercial, 9),
      price, total, ref, refprice, case when refprice is null then null else origin end,
      p_purchase ->> 'notes', true, true, false,
      independent
    ) returning * into line;
  else
    select l.* into line
      from public.qb_merchandise_receipt_lines l
      join public.qb_merchandise_receipts r on r.id = l.receipt_id
     where l.id = p_line_id and l.is_warehouse_purchase and r.status = 'borrador'
     for update of l, r;
    if line.id is null or line.product_id <> product then
      raise exception 'Solo se puede editar el borrador original.';
    end if;
    if line.updated_at is distinct from p_expected_updated_at then
      raise exception 'QB_PURCHASE_DRAFT_CONFLICT' using errcode = '40001';
    end if;
    before_data := to_jsonb(line);
    receipt := line.receipt_id;
    update public.qb_merchandise_receipt_lines set
      source_kind = 'commercial_unmeasured',
      source_unit_id = null,
      product_presentation_id = null,
      allowed_unit_id = null,
      source_label = label,
      source_quantity = commercial,
      base_unit_id = line_base_unit_id,
      base_unit_symbol = coalesce(line_base_unit_symbol, target.symbol),
      base_quantity = physical,
      conversion_factor_to_base = round(physical / commercial, 9),
      unit_cost = price,
      total_cost = total,
      reference_unit_id = ref,
      reference_price = refprice,
      reference_price_origin = case when refprice is null then null else origin end,
      notes = p_purchase ->> 'notes',
      actual_base_quantity_recorded = true,
      physical_inventory_unit_id = independent
    where id = line.id
    returning * into line;
  end if;

  insert into public.qb_conversion_snapshots(
    source_table, source_id, product_id, dimension_code, source_kind, source_label,
    source_quantity, base_unit_id, base_unit_symbol, base_quantity,
    conversion_factor_to_base, snapshot, created_by
  ) values (
    'qb_merchandise_receipt_lines', line.id, product,
    (select d.code from public.qb_unit_dimensions d where d.id = target.dimension_id),
    'commercial_unmeasured', label, commercial, line_base_unit_id,
    coalesce(line_base_unit_symbol, target.symbol), physical,
    round(physical / commercial, 9), proof, actor
  ) returning id into snapshot;

  update public.qb_merchandise_receipt_lines set conversion_snapshot_id = snapshot where id = line.id;

  if independent is not null then
    perform private.remember_qb_physical_order_unit(product, label, base);
    perform private.remember_qb_physical_order_unit(product, target.symbol, base);
  end if;

  insert into public.audit_logs(user_id, action, entity_type, entity_id, metadata)
  values (actor, 'save_qb_physical_purchase', 'qb_merchandise_receipt_line', line.id,
    jsonb_build_object('before', before_data, 'physical', proof, 'total_cost', total));

  return receipt;
end;
$$;
revoke all on function public.save_qb_physical_warehouse_purchase(uuid, timestamptz, jsonb, numeric, uuid) from public, anon;
grant execute on function public.save_qb_physical_warehouse_purchase(uuid, timestamptz, jsonb, numeric, uuid) to authenticated;

create or replace function private.confirm_qb_physical_purchase(p_receipt uuid)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  line public.qb_merchandise_receipt_lines%rowtype;
  receipt public.qb_merchandise_receipts%rowtype;
  before_qty numeric;
  movement uuid;
  actor uuid := auth.uid();
  v_today date := (now() at time zone 'America/La_Paz')::date;
begin
  if actor is null or not coalesce(public.current_user_role() in ('admin', 'administrador', 'inventario', 'supervisor'), false) then
    raise exception 'No tienes permiso para confirmar compras.' using errcode = '42501';
  end if;
  select * into receipt from public.qb_merchandise_receipts where id = p_receipt for update;
  if receipt.status = 'confirmado' then
    if not exists(
      select 1 from public.qb_merchandise_receipt_lines l
      join public.qb_merchandise_receipt_movements rm on rm.line_id = l.id
      join public.inventory_movements im on im.id = rm.inventory_movement_id
      join public.inventory_lots lot on lot.source_receipt_movement_id = rm.id
      where l.receipt_id = p_receipt
        and im.physical_inventory_unit_id = l.physical_inventory_unit_id
        and lot.physical_inventory_unit_id = l.physical_inventory_unit_id
        and im.quantity = l.base_quantity
        and lot.initial_quantity = l.base_quantity
    ) then
      raise exception 'La compra confirmada tiene trazabilidad incompleta.';
    end if;
    return p_receipt;
  end if;
  if receipt.status is distinct from 'borrador' or (select count(*) from public.qb_merchandise_receipt_lines where receipt_id = p_receipt) <> 1 then
    raise exception 'Compra física no válida.';
  end if;
  select * into strict line from public.qb_merchandise_receipt_lines where receipt_id = p_receipt for update;
  if line.physical_inventory_unit_id is null or line.base_unit_id <> line.physical_inventory_unit_id or not line.actual_base_quantity_recorded or line.base_quantity <= 0 then
    raise exception 'Completa la cantidad física de la compra.';
  end if;
  perform 1 from public.products where id = line.product_id and is_active for update;
  if not found then
    raise exception 'Producto inactivo.';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(line.product_id::text || ':' || line.base_unit_id::text, 0));
  before_qty := private.qb_physical_stock(line.product_id, line.base_unit_id);
  insert into public.inventory_movements(product_id, movement_type, quantity, stock_before, stock_after, reason, notes, created_by, physical_inventory_unit_id)
  values (line.product_id, 'entrada', line.base_quantity, before_qty, before_qty + line.base_quantity, 'Compra física QB', line.notes, actor, line.base_unit_id)
  returning id into movement;
  update public.qb_merchandise_receipts set status = 'confirmado', confirmed_by = actor, confirmed_at = now(), updated_by = actor where id = p_receipt;
  insert into public.qb_merchandise_receipt_movements(receipt_id, line_id, product_id, inventory_movement_id, movement_type, movement_role, movement_quantity)
  values (p_receipt, line.id, line.product_id, movement, 'entrada', 'direct_entry', line.base_quantity);
  insert into public.audit_logs(user_id, action, entity_type, entity_id, metadata)
  values (actor, 'confirm_qb_physical_purchase', 'qb_merchandise_receipt', p_receipt,
    jsonb_build_object('physical_inventory_unit_id', line.base_unit_id, 'quantity', line.base_quantity, 'inventory_movement_id', movement));

  -- Refresh draft receipts matching same operational/purchase date without faking FIFO.
  perform private.refresh_qb_draft_receipts_for_product_date(line.product_id, receipt.receipt_date);
  if receipt.receipt_date is distinct from v_today then
    perform private.refresh_qb_draft_receipts_for_product_date(line.product_id, v_today);
  end if;
  return p_receipt;
end;
$$;
revoke all on function private.confirm_qb_physical_purchase(uuid) from public, anon, authenticated;

create or replace function public.confirm_qb_warehouse_purchase_draft(p_receipt_id uuid)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_user uuid := auth.uid();
  v_role text;
  v_receipt public.qb_merchandise_receipts%rowtype;
  v_lines integer;
  v_movements integer;
  v_line record;
  v_today date := (now() at time zone 'America/La_Paz')::date;
begin
  if v_user is null then raise exception 'Inicia sesión para confirmar el ingreso.'; end if;
  select role into v_role from public.profiles where id = v_user and is_active = true;
  if v_role is null or not coalesce(v_role in ('admin', 'administrador', 'inventario', 'supervisor'), false) then
    raise exception 'No tienes permisos para confirmar compras.';
  end if;
  select * into v_receipt from public.qb_merchandise_receipts where id = p_receipt_id for update;
  if v_receipt.id is null then raise exception 'Compra no encontrada.'; end if;
  if exists(select 1 from public.qb_merchandise_receipt_lines where receipt_id = p_receipt_id and physical_inventory_unit_id is not null) then
    return private.confirm_qb_physical_purchase(p_receipt_id);
  end if;
  select count(*) into v_lines from public.qb_merchandise_receipt_lines
   where receipt_id = p_receipt_id and is_warehouse_purchase = true;
  if v_lines = 0 or exists (select 1 from public.qb_merchandise_receipt_lines
     where receipt_id = p_receipt_id and is_warehouse_purchase = false) then
    raise exception 'El ingreso no corresponde exclusivamente a compras de almacén.';
  end if;
  select count(*) into v_movements from public.qb_merchandise_receipt_movements where receipt_id = p_receipt_id;
  if v_receipt.status = 'confirmado' then
    if v_movements = v_lines and not exists (
      select 1 from public.qb_merchandise_receipt_lines line
       where line.receipt_id = p_receipt_id and line.actual_base_quantity_recorded = false and line.source_kind = 'commercial_unmeasured'
    ) and not exists (
      select 1 from public.qb_merchandise_receipt_lines line
       where line.receipt_id = p_receipt_id and not exists (
         select 1 from public.qb_merchandise_receipt_movements receipt_movement
         join public.inventory_movements inventory_movement on inventory_movement.id = receipt_movement.inventory_movement_id
          where receipt_movement.line_id = line.id and receipt_movement.receipt_id = p_receipt_id
            and receipt_movement.movement_type = 'entrada' and receipt_movement.movement_quantity = line.base_quantity
            and inventory_movement.product_id = line.product_id and inventory_movement.movement_type = 'entrada'
            and inventory_movement.quantity = round(line.base_quantity, 3)
       )
    ) then return p_receipt_id; end if;
    raise exception 'La compra confirmada tiene movimientos incompletos; requiere revisión administrativa.';
  end if;
  if v_receipt.status <> 'borrador' then raise exception 'Solo se confirma una compra borrador.'; end if;
  perform public.confirm_qb_merchandise_receipt(p_receipt_id);

  for v_line in select distinct product_id from public.qb_merchandise_receipt_lines where receipt_id = p_receipt_id loop
    perform private.refresh_qb_draft_receipts_for_product_date(v_line.product_id, v_receipt.receipt_date);
    if v_receipt.receipt_date is distinct from v_today then
      perform private.refresh_qb_draft_receipts_for_product_date(v_line.product_id, v_today);
    end if;
  end loop;
  return p_receipt_id;
end;
$$;
revoke all on function public.confirm_qb_warehouse_purchase_draft(uuid) from public, anon;
grant execute on function public.confirm_qb_warehouse_purchase_draft(uuid) to authenticated;

-- ============================================================================
-- 6. Same-day reconciliation compatible with equivalent canonical units
-- ============================================================================

create or replace function private.reconcile_qb_same_day_pending_for_product(
  p_product_id uuid,
  p_operational_date date,
  p_receipt_id uuid default null::uuid,
  p_actor_id uuid default null::uuid
)
returns numeric
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_stock numeric(18, 6);
  v_orig_unit_id uuid;
  v_orig_canonical uuid;
  v_source record;
  v_request public.qb_same_day_reconciliation_requests%rowtype;
  v_available numeric(18, 6);
  v_amount numeric(18, 6);
  v_after numeric(18, 6);
  v_inventory_movement_id uuid;
  v_allocation_total numeric(18, 6) := 0;
begin
  select stock_current into v_stock
  from public.products
  where id = p_product_id and is_active and coalesce(is_qb_loss_product, false) = false
  for update;
  if v_stock is null then
    raise exception 'Producto no disponible para conciliación.';
  end if;

  select coalesce(base_inventory_unit_id, inventory_unit_id, base_unit_id)
    into v_orig_unit_id
    from public.qb_product_unit_settings
   where product_id = p_product_id;
  v_orig_canonical := private.qb_canonical_physical_unit_id(v_orig_unit_id);

  for v_source in
    select
      receipt_movement.id as source_id,
      lot.id as lot_id,
      lot.physical_inventory_unit_id as basis,
      greatest(least(lot.remaining_quantity, lot.initial_quantity - coalesce(allocated.quantity, 0)), 0) as available
    from public.qb_merchandise_receipt_movements receipt_movement
    join public.qb_merchandise_receipts receipt on receipt.id = receipt_movement.receipt_id
    join public.inventory_lots lot on lot.source_receipt_movement_id = receipt_movement.id
    left join lateral (
      select sum(allocation.quantity) as quantity
      from public.qb_same_day_reconciliation_allocations allocation
      where allocation.source_receipt_movement_id = receipt_movement.id
    ) allocated on true
    where receipt.status = 'confirmado'
      and (receipt.confirmed_at at time zone 'America/La_Paz')::date = p_operational_date
      and (p_receipt_id is null or receipt.id = p_receipt_id)
      and receipt_movement.product_id = p_product_id
      and receipt_movement.movement_type = 'entrada'
      and receipt_movement.movement_role in ('direct_entry', 'classified_output')
      and receipt_movement.inventory_movement_id is not null
    order by receipt.confirmed_at, lot.received_at, lot.created_at, receipt_movement.id
    for update of lot
  loop
    if v_source.basis is not null then
      perform pg_advisory_xact_lock(hashtextextended(p_product_id::text || ':' || v_source.basis::text, 0));
      v_stock := private.qb_physical_stock(p_product_id, v_source.basis);
    else
      select stock_current into v_stock from public.products where id = p_product_id;
    end if;

    v_available := v_source.available;
    while v_available > 0 and v_stock > 0 loop
      select request.* into v_request
      from public.qb_same_day_reconciliation_requests request
      join public.qb_order_delivery_movements delivery on delivery.id = request.delivery_movement_id
      join public.qb_order_preparation_items prep on prep.id = delivery.preparation_item_id
      join public.qb_order_items item on item.id = prep.order_item_id
      where request.product_id = p_product_id
        and private.qb_physical_qty_factor(
              coalesce(v_source.basis, v_orig_unit_id),
              coalesce(item.physical_inventory_unit_id, item.base_unit_id)
            ) = 1
        and request.operational_date <= p_operational_date
        and request.classification = 'pending'
        and request.cancelled_at is null
        and request.status <> 'cancelled'
        and request.pending_quantity - request.reconciled_quantity >= case when v_source.basis is null then 0.001 else 0.000001 end
      order by delivery.delivered_at, delivery.id, request.id
      limit 1
      for update of request;
      exit when not found;

      v_amount := trunc(least(v_available, v_stock, v_request.pending_quantity - v_request.reconciled_quantity), case when v_source.basis is null then 3 else 6 end);
      exit when v_amount <= 0;
      v_after := v_stock - v_amount;

      insert into public.inventory_movements(product_id, movement_type, quantity, stock_before, stock_after, reason, notes, created_by, physical_inventory_unit_id)
      values (
        p_product_id, 'salida', v_amount, v_stock, v_after, 'Conciliación de entrega QB',
        'Conciliación ' || v_request.id::text || ', pedido ' || v_request.order_id::text || ', ingreso ' || v_source.source_id::text,
        p_actor_id, v_source.basis
      ) returning id into v_inventory_movement_id;

      if v_source.basis is null then
        update public.products set stock_current = v_after where id = p_product_id;
      end if;

      insert into public.qb_same_day_reconciliation_allocations(
        request_id, source_receipt_movement_id, inventory_movement_id, quantity, allocated_by
      ) values (v_request.id, v_source.source_id, v_inventory_movement_id, v_amount, p_actor_id);

      perform private.consume_inventory_fifo_for_reconciliation(
        v_request.delivery_movement_id, v_inventory_movement_id, p_product_id, v_amount
      );

      update public.qb_same_day_reconciliation_requests
      set reconciled_quantity = reconciled_quantity + v_amount,
          status = case when reconciled_quantity + v_amount >= pending_quantity then 'reconciled' else 'partial' end,
          updated_at = now()
      where id = v_request.id;

      v_available := v_available - v_amount;
      v_stock := v_after;
      v_allocation_total := v_allocation_total + v_amount;
    end loop;
  end loop;

  if v_allocation_total > 0 then
    perform private.refresh_qb_draft_receipts_for_product_date(p_product_id, p_operational_date);
  end if;

  return v_allocation_total;
end;
$$;
revoke all on function private.reconcile_qb_same_day_pending_for_product(uuid, date, uuid, uuid) from public, anon, authenticated;

-- Also update FIFO consumption for delivery so original legacy_1 KG orders can
-- draw from equivalent physical_lots(kg) without double-decrementing stock_current.
create or replace function public.consume_inventory_fifo_for_delivery()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_remaining numeric(18, 6) := new.warehouse_base_quantity;
  v_take numeric(18, 6);
  v_stock_before numeric(18, 6);
  v_movement_quantity numeric(18, 6);
  v_lot_total numeric(18, 6);
  v_gap numeric(18, 6);
  v_orig_unit_id uuid;
  v_orig_canonical uuid;
  v_transferred_from_equiv numeric(18, 6) := 0;
  v_lot record;
begin
  if exists(select 1 from public.inventory_movements where id = new.inventory_movement_id and physical_inventory_unit_id is not null) then
    perform private.consume_qb_physical_fifo(new.id);
    return new;
  end if;
  if new.inventory_movement_id is null or coalesce(v_remaining, 0) <= 0 then
    return new;
  end if;

  select movement.stock_before, movement.quantity
    into v_stock_before, v_movement_quantity
    from public.inventory_movements movement
   where movement.id = new.inventory_movement_id
     and movement.product_id = new.product_id
     and movement.movement_type = 'salida';
  if v_stock_before is null or v_movement_quantity <> v_remaining then
    raise exception 'La salida de inventario no coincide con la cantidad retirada de bodega.';
  end if;

  insert into public.inventory_fifo_consumption_runs(inventory_movement_id)
  values (new.inventory_movement_id)
  on conflict (inventory_movement_id) do nothing;
  if not found then
    return new;
  end if;

  select coalesce(base_inventory_unit_id, inventory_unit_id, base_unit_id)
    into v_orig_unit_id
    from public.qb_product_unit_settings
   where product_id = new.product_id;
  v_orig_canonical := private.qb_canonical_physical_unit_id(v_orig_unit_id);

  select coalesce(sum(remaining_quantity), 0) into v_lot_total
    from public.inventory_lots where physical_inventory_unit_id is null and product_id = new.product_id;

  v_gap := greatest(v_lot_total - greatest(v_stock_before, 0), 0);
  if v_gap > 0 then
    for v_lot in
      select id, remaining_quantity, unit_cost from public.inventory_lots
       where physical_inventory_unit_id is null and product_id = new.product_id and remaining_quantity > 0
       order by received_at, created_at, id for update
    loop
      exit when v_gap <= 0;
      v_take := least(v_gap, v_lot.remaining_quantity);
      update public.inventory_lots set remaining_quantity = remaining_quantity - v_take where id = v_lot.id;
      insert into public.inventory_lot_writeoffs(lot_id, detected_delivery_movement_id, quantity, unit_cost)
      values (v_lot.id, new.id, v_take, v_lot.unit_cost);
      v_gap := v_gap - v_take;
    end loop;
  end if;

  -- First consume original-pool lots (physical_inventory_unit_id IS NULL).
  for v_lot in
    select id, remaining_quantity, unit_cost
      from public.inventory_lots
     where physical_inventory_unit_id is null and product_id = new.product_id and remaining_quantity > 0
     order by received_at, created_at, id
     for update
  loop
    exit when v_remaining <= 0;
    v_take := least(v_remaining, v_lot.remaining_quantity);
    update public.inventory_lots set remaining_quantity = remaining_quantity - v_take where id = v_lot.id;
    insert into public.inventory_lot_consumptions(
      lot_id, product_id, delivery_movement_id, inventory_movement_id,
      quantity_consumed, unit_cost, total_cost, cost_status
    ) values (
      v_lot.id, new.product_id, new.id, new.inventory_movement_id,
      v_take, v_lot.unit_cost,
      case when v_lot.unit_cost is null or v_lot.unit_cost <= 0 then null else round(v_take * v_lot.unit_cost, 8) end,
      case when v_lot.unit_cost is null or v_lot.unit_cost <= 0 then 'historical_unknown' else 'known' end
    );
    v_remaining := v_remaining - v_take;
  end loop;

  -- Then consume equivalent physical lots (e.g. peso/kg for legacy KG/LIBRA/ARROBA/CUARTILLA)
  -- converting quantity and unit cost by the exact physical factor, and offsetting stock_current
  -- in original units so the consolidated balance is never double-decremented.
  if v_remaining > 0 and v_orig_unit_id is not null then
    for v_lot in
      select id, remaining_quantity, unit_cost, physical_inventory_unit_id
        from public.inventory_lots
       where physical_inventory_unit_id is not null
         and private.qb_physical_qty_factor(physical_inventory_unit_id, v_orig_unit_id) is not null
         and product_id = new.product_id
         and remaining_quantity > 0
       order by received_at, created_at, id
       for update
    loop
      exit when v_remaining <= 0;
      declare
        v_lot_to_orig numeric := private.qb_physical_qty_factor(v_lot.physical_inventory_unit_id, v_orig_unit_id);
        v_lot_avail_orig numeric(18, 6) := round(v_lot.remaining_quantity * v_lot_to_orig, 6);
        v_take_orig numeric(18, 6);
        v_take_lot numeric(18, 6);
      begin
        if v_lot_avail_orig <= 0 then
          continue;
        end if;
        v_take_orig := least(v_remaining, v_lot_avail_orig);
        v_take_lot := case
          when v_take_orig >= v_lot_avail_orig - 0.000001 then v_lot.remaining_quantity
          else least(v_lot.remaining_quantity, round(v_take_orig / v_lot_to_orig, 6))
        end;
        update public.inventory_lots set remaining_quantity = remaining_quantity - v_take_lot where id = v_lot.id;
        insert into public.inventory_lot_consumptions(
          lot_id, product_id, delivery_movement_id, inventory_movement_id,
          quantity_consumed, unit_cost, total_cost, cost_status, physical_inventory_unit_id
        ) values (
          v_lot.id, new.product_id, new.id, new.inventory_movement_id,
          v_take_orig,
          case when v_lot.unit_cost is null then null else round(v_lot.unit_cost / v_lot_to_orig, 8) end,
          case when v_lot.unit_cost is null then null else round(v_take_lot * v_lot.unit_cost, 8) end,
          case when v_lot.unit_cost is null then 'historical_unknown' else 'known' end,
          v_lot.physical_inventory_unit_id
        );
        v_transferred_from_equiv := v_transferred_from_equiv + v_take_orig;
        v_remaining := v_remaining - v_take_orig;
      end;
    end loop;

    if v_transferred_from_equiv > 0 then
      update public.products
         set stock_current = stock_current + v_transferred_from_equiv
       where id = new.product_id;
    end if;
  end if;

  if v_remaining > 0 then
    insert into public.inventory_lot_consumptions(
      lot_id, product_id, delivery_movement_id, inventory_movement_id,
      quantity_consumed, unit_cost, total_cost, cost_status
    ) values (
      null, new.product_id, new.id, new.inventory_movement_id,
      v_remaining, null, null, 'historical_unknown'
    );
  end if;

  return new;
end;
$$;

-- ============================================================================
-- 7. Unified audited stock adjustment / merma / reset-to-zero RPC
-- ============================================================================

create or replace function public.register_qb_stock_adjustment(
  p_product uuid,
  p_physical_unit_id uuid,
  p_type text,
  p_quantity numeric,
  p_expected_stock numeric,
  p_unit_cost numeric,
  p_reason text,
  p_notes text,
  p_key uuid
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  actor uuid := auth.uid();
  old_stock numeric(18, 6);
  new_stock numeric(18, 6);
  delta numeric(18, 6);
  needed numeric(18, 6);
  take numeric(18, 6);
  orig_stock numeric(18, 6);
  orig_unit_id uuid;
  orig_canonical uuid;
  v_param_to_orig numeric;
  v_lot_to_orig numeric;
  v_lot_avail_orig numeric(18, 6);
  take_orig numeric(18, 6);
  take_lot numeric(18, 6);
  orig_pool_delta numeric(18, 6) := 0;
  lot record;
  fingerprint text;
begin
  if actor is null or not coalesce(public.current_user_role() in ('admin', 'administrador', 'inventario'), false) then
    raise exception 'No tienes permiso para ajustar inventario.' using errcode = '42501';
  end if;

  if p_key is null
     or p_product is null
     or p_type is null
     or p_type not in ('entrada', 'salida', 'ajuste', 'merma')
     or p_quantity is null
     or p_quantity < 0
     or p_quantity > 999999999
     or p_quantity <> round(p_quantity, 6)
     or p_quantity::text in ('NaN', 'Infinity', '-Infinity')
     or (p_type <> 'ajuste' and p_quantity = 0)
     or length(trim(coalesce(p_reason, ''))) not between 3 and 500
     or length(coalesce(p_notes, '')) > 2000 then
    raise exception 'Revisa tipo de movimiento, cantidad y motivo obligatorio (mínimo 3 caracteres).';
  end if;

  if p_unit_cost is not null
     and (p_unit_cost < 0 or p_unit_cost > 999999999 or p_unit_cost::text in ('NaN', 'Infinity', '-Infinity')) then
    raise exception 'Costo inválido.';
  end if;

  fingerprint := md5(jsonb_build_array(p_product, p_physical_unit_id, p_type, p_quantity, p_unit_cost, trim(p_reason), p_notes)::text);
  perform pg_advisory_xact_lock(hashtextextended(p_key::text, 0));

  if exists(select 1 from public.inventory_movements where id = p_key) then
    if exists(
      select 1 from public.audit_logs
       where entity_id = p_key
         and user_id = actor
         and action = 'adjust_qb_physical_inventory'
         and metadata ->> 'fingerprint' = fingerprint
    ) then
      return p_key;
    end if;
    raise exception 'La clave del ajuste ya corresponde a otra operación.' using errcode = '23505';
  end if;

  select stock_current::numeric into orig_stock
    from public.products
   where id = p_product and is_active
   for update;
  if orig_stock is null then
    raise exception 'Producto no disponible o inactivo.';
  end if;

  select coalesce(base_inventory_unit_id, inventory_unit_id, base_unit_id)
    into orig_unit_id
    from public.qb_product_unit_settings
   where product_id = p_product;
  orig_canonical := private.qb_canonical_physical_unit_id(orig_unit_id);

  if p_physical_unit_id is not null then
    if private.qb_physical_inventory_base(p_physical_unit_id) is distinct from p_physical_unit_id then
      raise exception 'Unidad física inválida.';
    end if;
    -- If caller passed a physically equivalent unit (e.g. peso/kg for legacy KG/LIBRA/ARROBA/CUARTILLA),
    -- convert quantity, expected stock and unit cost into orig_unit_id before routing to original pool.
    v_param_to_orig := private.qb_physical_qty_factor(p_physical_unit_id, orig_unit_id);
    if v_param_to_orig is not null then
      p_quantity := round(p_quantity * v_param_to_orig, 6);
      if p_expected_stock is not null then
        p_expected_stock := round(p_expected_stock * v_param_to_orig, 6);
      end if;
      if p_unit_cost is not null then
        p_unit_cost := round(p_unit_cost / v_param_to_orig, 8);
      end if;
      p_physical_unit_id := null;
    elsif not exists(select 1 from public.inventory_lots where product_id = p_product and physical_inventory_unit_id = p_physical_unit_id) then
      raise exception 'El producto no tiene un saldo independiente en esa unidad.';
    end if;
  end if;

  if p_physical_unit_id is not null then
    perform pg_advisory_xact_lock(hashtextextended(p_product::text || ':' || p_physical_unit_id::text, 0));
    old_stock := private.qb_physical_stock(p_product, p_physical_unit_id);
  else
    if orig_canonical is not null then
      perform pg_advisory_xact_lock(hashtextextended(p_product::text || ':' || orig_canonical::text, 0));
    end if;
    old_stock := private.qb_consolidated_original_stock(p_product);
  end if;

  if p_expected_stock is not null and abs(p_expected_stock - old_stock) > 0.000001 then
    raise exception 'El saldo cambió mientras editabas. Recarga antes de confirmar.' using errcode = '40001';
  end if;

  new_stock := case p_type
    when 'ajuste' then p_quantity
    when 'entrada' then old_stock + p_quantity
    else old_stock - p_quantity
  end;

  if new_stock < 0 then
    raise exception 'El movimiento no puede dejar saldo negativo (actual: %, solicitado: %).', old_stock, p_quantity;
  end if;

  delta := new_stock - old_stock;
  if delta = 0 then
    raise exception 'El ajuste no cambia el saldo actual.';
  end if;

  insert into public.inventory_movements(
    id, product_id, movement_type, quantity, stock_before, stock_after,
    reason, notes, created_by, physical_inventory_unit_id
  ) values (
    p_key, p_product, p_type, abs(delta), old_stock, new_stock,
    trim(p_reason), nullif(trim(coalesce(p_notes, '')), ''), actor, p_physical_unit_id
  );

  if p_physical_unit_id is not null then
    if delta > 0 then
      insert into public.inventory_lots(
        product_id, initial_quantity, remaining_quantity, unit_cost,
        received_at, physical_inventory_unit_id, source_inventory_adjustment_id
      ) values (
        p_product, delta, delta, p_unit_cost,
        clock_timestamp(), p_physical_unit_id, p_key
      );
    else
      needed := -delta;
      for lot in
        select * from public.inventory_lots
         where product_id = p_product
           and physical_inventory_unit_id = p_physical_unit_id
           and remaining_quantity > 0
         order by received_at, created_at, id
         for update
      loop
        exit when needed <= 0;
        take := least(needed, lot.remaining_quantity);
        update public.inventory_lots set remaining_quantity = remaining_quantity - take where id = lot.id;
        insert into public.inventory_lot_writeoffs(lot_id, quantity, unit_cost, inventory_adjustment_id)
        values (lot.id, take, lot.unit_cost, p_key);
        needed := needed - take;
      end loop;
      if needed > 0 then
        raise exception 'Los lotes no concilian con el saldo físico.';
      end if;
    end if;
  else
    if delta > 0 then
      update public.products set stock_current = orig_stock + delta where id = p_product;
      insert into public.inventory_lots(
        product_id, initial_quantity, remaining_quantity, unit_cost,
        received_at, physical_inventory_unit_id, source_inventory_adjustment_id
      ) values (
        p_product, delta, delta, p_unit_cost,
        clock_timestamp(), null, p_key
      );
    else
      needed := -delta;
      -- Step 1: Drain original-pool lots (NULL physical unit); decrement stock_current accordingly.
      for lot in
        select * from public.inventory_lots
         where product_id = p_product
           and physical_inventory_unit_id is null
           and remaining_quantity > 0
         order by received_at, created_at, id
         for update
      loop
        exit when needed <= 0;
        take := least(needed, lot.remaining_quantity);
        update public.inventory_lots set remaining_quantity = remaining_quantity - take where id = lot.id;
        insert into public.inventory_lot_writeoffs(lot_id, quantity, unit_cost, inventory_adjustment_id)
        values (lot.id, take, lot.unit_cost, p_key);
        orig_pool_delta := orig_pool_delta + take;
        needed := needed - take;
      end loop;

      -- Step 2: Drain physically equivalent lots (e.g. peso/kg for legacy KG/LIBRA/ARROBA/CUARTILLA),
      -- converting each lot quantity to orig_unit_id before decrementing needed.
      -- Do NOT decrement products.stock_current for this portion to avoid double deduction.
      if needed > 0 and orig_unit_id is not null then
        for lot in
          select * from public.inventory_lots
           where product_id = p_product
             and physical_inventory_unit_id is not null
             and private.qb_physical_qty_factor(physical_inventory_unit_id, orig_unit_id) is not null
             and remaining_quantity > 0
           order by received_at, created_at, id
           for update
        loop
          exit when needed <= 0;
          v_lot_to_orig := private.qb_physical_qty_factor(lot.physical_inventory_unit_id, orig_unit_id);
          v_lot_avail_orig := round(lot.remaining_quantity * v_lot_to_orig, 6);
          if v_lot_avail_orig <= 0 then
            continue;
          end if;
          take_orig := least(needed, v_lot_avail_orig);
          take_lot := case
            when needed >= v_lot_avail_orig - 0.000001 then lot.remaining_quantity
            else least(lot.remaining_quantity, round(take_orig / v_lot_to_orig, 6))
          end;
          update public.inventory_lots set remaining_quantity = remaining_quantity - take_lot where id = lot.id;
          insert into public.inventory_lot_writeoffs(lot_id, quantity, unit_cost, inventory_adjustment_id)
          values (lot.id, take_lot, lot.unit_cost, p_key);
          needed := greatest(needed - take_orig, 0);
        end loop;
      end if;

      -- Step 3: Remaining reduction comes from unlotted historical original stock.
      if needed > 0 then
        if orig_stock - orig_pool_delta < needed then
          raise exception 'Los lotes no concilian con el saldo disponible.';
        end if;
        orig_pool_delta := orig_pool_delta + needed;
      end if;

      if orig_pool_delta > 0 then
        update public.products set stock_current = orig_stock - orig_pool_delta where id = p_product;
      end if;
    end if;
  end if;

  insert into public.audit_logs(user_id, action, entity_type, entity_id, metadata)
  values (
    actor, 'adjust_qb_physical_inventory', 'inventory_movement', p_key,
    jsonb_build_object(
      'fingerprint', fingerprint,
      'movement_type', p_type,
      'physical_inventory_unit_id', p_physical_unit_id,
      'stock_before', old_stock,
      'stock_after', new_stock,
      'reset_to_zero', (p_type = 'ajuste' and new_stock = 0),
      'reason', trim(p_reason),
      'unit_cost', p_unit_cost,
      'cost_known', p_unit_cost is not null
    )
  );

  return p_key;
end;
$$;
revoke all on function public.register_qb_stock_adjustment(uuid, uuid, text, numeric, numeric, numeric, text, text, uuid) from public, anon;
grant execute on function public.register_qb_stock_adjustment(uuid, uuid, text, numeric, numeric, numeric, text, text, uuid) to authenticated;

-- ============================================================================
-- 8. Kardex with writeoffs & consolidated equivalent units
-- ============================================================================

create or replace function public.get_qb_inventory_kardex(
  p_date_from date default null::date,
  p_date_to date default null::date,
  p_product_id uuid default null::uuid,
  p_movement_type text default 'all'::text,
  p_search text default null::text,
  p_order text default 'desc'::text,
  p_page_size integer default 50,
  p_offset integer default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog
as $$
declare
  v_user uuid := auth.uid();
  v_role text;
  v_result jsonb;
begin
  if v_user is null then raise exception 'Inicia sesión para consultar el Kardex.'; end if;
  select role into v_role from public.profiles where id = v_user and is_active = true;
  if v_role is null or not coalesce(v_role in ('admin', 'administrador', 'inventario', 'supervisor'), false) then
    raise exception 'No tienes permiso para consultar movimientos de inventario.';
  end if;
  if p_date_from is not null and p_date_to is not null and p_date_from > p_date_to then
    raise exception 'El rango de fechas no es válido.';
  end if;
  if p_movement_type is null or p_movement_type not in ('all', 'entrada', 'salida', 'merma', 'ajuste') then
    raise exception 'El tipo de movimiento no es válido.';
  end if;
  if p_order is null or p_order not in ('asc', 'desc') then raise exception 'El orden no es válido.'; end if;
  if p_page_size is null or p_page_size not between 1 and 1000 then raise exception 'Tamaño de página no válido.'; end if;
  if p_offset is null or p_offset < 0 then raise exception 'Página no válida.'; end if;
  if length(coalesce(p_search, '')) > 120 then raise exception 'La búsqueda es demasiado larga.'; end if;

  with movement_rows as (
    select
      movement.id::text as id,
      movement.product_id,
      case
        when private.qb_physical_qty_factor(
               coalesce(movement.physical_inventory_unit_id, settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id),
               coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
             ) is not null
          then coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
        else coalesce(movement.physical_inventory_unit_id, settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
      end as summary_group_unit_id,
      coalesce(
        private.qb_physical_qty_factor(
          coalesce(movement.physical_inventory_unit_id, settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id),
          coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
        ),
        1::numeric
      ) as summary_qty_factor,
      case
        when private.qb_physical_qty_factor(
               coalesce(movement.physical_inventory_unit_id, settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id),
               coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
             ) is not null
          then coalesce(orig_unit.symbol, unit.symbol, 'Unidad sin configurar')
        else coalesce(unit.symbol, 'Unidad sin configurar')
      end as summary_unit_symbol,
      movement.physical_inventory_unit_id,
      product.name as product_name,
      coalesce(unit.symbol, 'Unidad sin configurar') as unit_symbol,
      movement.movement_type,
      movement.quantity,
      movement.stock_before,
      movement.stock_after,
      movement.reason,
      movement.notes,
      movement.created_at,
      profile.full_name as responsible,
      case
        when receipt.id is not null then 'Compra / ingreso · ' || coalesce(nullif(receipt.reference_code, ''), left(receipt.id::text, 8))
        when delivery.id is not null then 'Entrega · ' || coalesce(order_row.public_reference, left(delivery.order_id::text, 8))
        when movement.movement_type = 'merma' then 'Merma · ' || left(movement.id::text, 8)
        when movement.movement_type = 'ajuste' then 'Ajuste · ' || left(movement.id::text, 8)
        when movement.movement_type = 'salida' then 'Salida manual · ' || left(movement.id::text, 8)
        else 'Referencia no disponible'
      end as reference,
      case
        when receipt.id is not null then '/ingresos'
        when delivery.id is not null then '/pedidos'
        else null
      end as reference_href,
      coalesce(fifo.lots, '[]'::jsonb) as fifo_lots,
      true as affects_stock
    from public.inventory_movements movement
    join public.products product on product.id = movement.product_id
    left join public.qb_product_unit_settings settings on settings.product_id = product.id
    left join public.qb_units orig_unit on orig_unit.id = coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
    left join public.qb_units unit on unit.id = coalesce(movement.physical_inventory_unit_id, settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
    left join public.profiles profile on profile.id = movement.created_by
    left join public.qb_merchandise_receipt_movements receipt_movement on receipt_movement.inventory_movement_id = movement.id
    left join public.qb_merchandise_receipts receipt on receipt.id = receipt_movement.receipt_id
    left join public.qb_order_delivery_movements delivery on delivery.inventory_movement_id = movement.id
    left join public.qb_orders order_row on order_row.id = delivery.order_id
    left join lateral (
      select jsonb_agg(item.obj order by item.received_at nulls first, item.created_at, item.sort_id) as lots
      from (
        select
          lot.received_at,
          consumption.created_at,
          consumption.id as sort_id,
          jsonb_build_object(
            'lot_id', consumption.lot_id,
            'received_at', lot.received_at,
            'quantity', consumption.quantity_consumed,
            'historical_unknown', consumption.lot_id is null
          ) as obj
        from public.inventory_lot_consumptions consumption
        left join public.inventory_lots lot on lot.id = consumption.lot_id
        where consumption.inventory_movement_id = movement.id
        union all
        select
          lot.received_at,
          wo.created_at,
          wo.id as sort_id,
          jsonb_build_object(
            'lot_id', wo.lot_id,
            'received_at', lot.received_at,
            'quantity', wo.quantity,
            'historical_unknown', false
          ) as obj
        from public.inventory_lot_writeoffs wo
        join public.inventory_lots lot on lot.id = wo.lot_id
        where wo.inventory_adjustment_id = movement.id
      ) item
    ) fifo on true

    union all

    select
      ('receipt-loss:' || loss.id::text) as id,
      line.product_id,
      case
        when private.qb_physical_qty_factor(
               coalesce(line.physical_inventory_unit_id, settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id),
               coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
             ) is not null
          then coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
        else coalesce(line.physical_inventory_unit_id, settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
      end as summary_group_unit_id,
      coalesce(
        private.qb_physical_qty_factor(
          coalesce(line.physical_inventory_unit_id, settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id),
          coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
        ),
        1::numeric
      ) as summary_qty_factor,
      case
        when private.qb_physical_qty_factor(
               coalesce(line.physical_inventory_unit_id, settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id),
               coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
             ) is not null
          then coalesce(orig_unit.symbol, line.base_unit_symbol, '—')
        else coalesce(line.base_unit_symbol, orig_unit.symbol, '—')
      end as summary_unit_symbol,
      line.physical_inventory_unit_id,
      product.name as product_name,
      coalesce(line.base_unit_symbol, orig_unit.symbol, '—') as unit_symbol,
      'merma'::text as movement_type,
      loss.movement_quantity as quantity,
      null::numeric as stock_before,
      null::numeric as stock_after,
      'Merma registrada en recepción'::text as reason,
      receipt.notes,
      loss.created_at,
      profile.full_name as responsible,
      'Compra / ingreso · ' || coalesce(nullif(receipt.reference_code, ''), left(receipt.id::text, 8)) as reference,
      '/ingresos'::text as reference_href,
      '[]'::jsonb as fifo_lots,
      false as affects_stock
    from public.qb_merchandise_receipt_movements loss
    join public.qb_merchandise_receipts receipt on receipt.id = loss.receipt_id and receipt.status = 'confirmado'
    join public.qb_merchandise_receipt_lines line on line.id = loss.line_id
    join public.products product on product.id = line.product_id
    left join public.qb_product_unit_settings settings on settings.product_id = line.product_id
    left join public.qb_units orig_unit on orig_unit.id = coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
    left join public.profiles profile on profile.id = receipt.confirmed_by
    where loss.movement_role = 'loss' and loss.inventory_movement_id is null
  ), filtered as (
    select row.* from movement_rows row
    where (p_date_from is null or row.created_at >= (p_date_from::timestamp at time zone 'America/La_Paz'))
      and (p_date_to is null or row.created_at < ((p_date_to + 1)::timestamp at time zone 'America/La_Paz'))
      and (p_product_id is null or row.product_id = p_product_id)
      and (p_movement_type = 'all' or row.movement_type = p_movement_type)
      and (nullif(btrim(coalesce(p_search, '')), '') is null or row.product_name ilike '%' || btrim(p_search) || '%')
  ), summary_by_product as (
    select
      f.product_id,
      f.product_name,
      f.summary_group_unit_id,
      max(f.summary_unit_symbol) as unit_symbol,
      round(sum(f.quantity * f.summary_qty_factor) filter (where f.movement_type = 'entrada'), 6) as inbound,
      round(sum(f.quantity * f.summary_qty_factor) filter (where f.movement_type = 'salida'), 6) as outbound,
      round(sum(f.quantity * f.summary_qty_factor) filter (where f.movement_type = 'merma'), 6) as waste,
      round(sum(case when f.movement_type = 'ajuste' and f.stock_before is not null and f.stock_after is not null then (f.stock_after - f.stock_before) * f.summary_qty_factor else 0 end), 6) as adjustment,
      count(*) as operations
    from filtered f
    group by f.product_id, f.product_name, f.summary_group_unit_id
  ), page_rows as (
    select * from filtered
    order by
      case when p_order = 'asc' then created_at end asc,
      case when p_order = 'desc' then created_at end desc,
      id asc
    offset p_offset limit p_page_size
  )
  select jsonb_build_object(
    'total', (select count(*) from filtered),
    'summary', jsonb_build_object(
      'operations', (select count(*) from filtered),
      'products', coalesce((
        select jsonb_agg(jsonb_build_object(
          'product_id', grouped.product_id,
          'product_name', grouped.product_name,
          'unit_symbol', grouped.unit_symbol,
          'inbound', coalesce(grouped.inbound, 0),
          'outbound', coalesce(grouped.outbound, 0),
          'waste', coalesce(grouped.waste, 0),
          'adjustment', coalesce(grouped.adjustment, 0),
          'operations', grouped.operations,
          'physical_inventory_unit_id', case
            when grouped.summary_group_unit_id = coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
              then null
            else grouped.summary_group_unit_id
          end,
          'stock_current', case
            when grouped.summary_group_unit_id is null
              or grouped.summary_group_unit_id = coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
              then private.qb_consolidated_original_stock(grouped.product_id)
            else private.qb_physical_stock(grouped.product_id, grouped.summary_group_unit_id)
          end
        ) order by grouped.product_name, grouped.unit_symbol)
        from summary_by_product grouped
        join public.products product on product.id = grouped.product_id
        left join public.qb_product_unit_settings settings on settings.product_id = grouped.product_id
      ), '[]'::jsonb)
    ),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', page.id,
        'product_id', page.product_id,
        'product_name', page.product_name,
        'unit_symbol', page.unit_symbol,
        'movement_type', page.movement_type,
        'quantity', page.quantity,
        'stock_before', page.stock_before,
        'stock_after', page.stock_after,
        'reason', page.reason,
        'notes', page.notes,
        'created_at', page.created_at,
        'responsible', page.responsible,
        'reference', page.reference,
        'reference_href', page.reference_href,
        'fifo_lots', page.fifo_lots,
        'affects_stock', page.affects_stock
      ) order by
        case when p_order = 'asc' then page.created_at end asc,
        case when p_order = 'desc' then page.created_at end desc,
        page.id asc)
      from page_rows page
    ), '[]'::jsonb)
  ) into v_result;

  return v_result;
end;
$$;
revoke all on function public.get_qb_inventory_kardex(date, date, uuid, text, text, text, integer, integer) from public, anon;
grant execute on function public.get_qb_inventory_kardex(date, date, uuid, text, text, text, integer, integer) to authenticated;

-- ============================================================================
-- 9. Receipt line cost initialization, FIFO lot dates & totals
-- ============================================================================

create or replace function public.snapshot_fifo_cost_for_new_receipt_line()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_pricing_mode text;
  v_delivery_count integer;
  v_delivery public.qb_order_delivery_movements%rowtype;
  v_delivery_item public.qb_order_delivery_items%rowtype;
  v_order public.qb_orders%rowtype;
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
  v_ref record;
  v_date_delivery date;
begin
  select receipt.pricing_mode
    into v_pricing_mode
    from public.qb_receipts receipt
   where receipt.id = new.receipt_id;

  if v_pricing_mode is distinct from 'line_cost_markup' then
    return new;
  end if;

  -- Clean initialization: never inherit legacy rules, Provisión precharge,
  -- unconsumed unrelated purchases, or prior manual receipt memory.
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

  if v_delivery_count > 0 then
    select *
      into v_delivery
      from public.qb_order_delivery_movements movement
     where movement.preparation_item_id = new.preparation_item_id
     order by movement.confirmation_version desc nulls last, movement.delivered_at desc, movement.id desc
     limit 1;
  end if;

  if v_delivery.id is not null then
    select * into v_delivery_item
      from public.qb_order_delivery_items item
     where item.id = v_delivery.delivery_item_id;

    select coalesce(req.reconciled_quantity, 0) into v_reconciled_qty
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

    if v_expected_fifo_qty > 0 and v_unreconciled_external <= 0.000001 then
      select
        coalesce(sum(consumption.quantity_consumed), 0),
        coalesce(
          sum(round(consumption.quantity_consumed * coalesce(consumption.unit_cost, lot.unit_cost), 8))
          filter (
            where consumption.cost_status = 'known'
              and consumption.total_cost is not null
              and coalesce(consumption.unit_cost, lot.unit_cost) is not null
              and (coalesce(consumption.unit_cost, lot.unit_cost) > 0 or (coalesce(consumption.unit_cost, lot.unit_cost) = 0 and consumption.physical_inventory_unit_id is not null))
          ),
          0
        ),
        count(*) filter (
          where consumption.cost_status <> 'known'
            or consumption.total_cost is null
            or coalesce(consumption.unit_cost, lot.unit_cost) is null
            or (coalesce(consumption.unit_cost, lot.unit_cost) < 0 or (coalesce(consumption.unit_cost, lot.unit_cost) = 0 and consumption.physical_inventory_unit_id is null))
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
      end if;
    end if;
  end if;

  -- Fallback: if no complete FIFO consumption exists yet, check for a confirmed
  -- purchase on the same operational/delivery date (distinct from FIFO).
  -- Never invent cost when a warehouse delivery consumed an explicitly unknown historical lot.
  if new.cost_source is null
     and v_unknown_count = 0
     and (v_delivery.id is null or v_unreconciled_external > 0.000001 or v_expected_fifo_qty <= 0) then
    select * into v_order from public.qb_orders where id = new.order_id;
    v_date_delivery := case
      when v_delivery.delivered_at is not null then (v_delivery.delivered_at at time zone 'America/La_Paz')::date
      when v_order.delivered_at is not null then (v_order.delivered_at at time zone 'America/La_Paz')::date
      else null
    end;

    select * into v_ref
    from private.resolve_same_day_purchase_reference_cost(
      new.product_id,
      new.base_unit_id,
      new.delivered_base_quantity,
      new.actual_weight_kg,
      v_date_delivery,
      v_order.operational_date
    );

    if v_ref.purchase_line_id is not null then
      new.cost_total_input_precise := v_ref.cost_total_input;
      new.cost_base_unit_snapshot := v_ref.cost_base_unit;
      new.cost_total_precise := v_ref.cost_total_input;
      new.cost_source := 'purchase_reference';
      new.cost_calculation_status := 'ready';
      new.cost_basis_snapshot := v_ref.cost_basis;
      new.cost_rate_snapshot := v_ref.cost_rate;
      new.cost_reference_unit_id_snapshot := v_ref.cost_ref_unit_id;
      new.cost_reference_unit_symbol_snapshot := v_ref.cost_ref_unit_symbol;
      new.cost_reference_factor_to_kg_snapshot := v_ref.cost_ref_factor_to_kg;
      new.cost_quantity_snapshot := v_ref.cost_quantity;
      new.cost_rule_snapshot := jsonb_build_object(
        'kind', 'same_day_purchase_reference',
        'purchase_line_id', v_ref.purchase_line_id,
        'purchase_date', v_ref.purchase_date,
        'purchase_label', v_ref.purchase_label,
        'purchase_total_cost', v_ref.purchase_total_cost,
        'purchase_base_quantity', v_ref.purchase_base_qty,
        'purchase_base_symbol', v_ref.purchase_base_symbol
      );
      new.receipt_cost_saved_at := now();
      new.warehouse_purchase_line_id := v_ref.purchase_line_id;
    end if;
  end if;

  if new.cost_source is not null then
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
      new.sale_total_precise := round(coalesce(new.cost_total_input_precise, new.delivered_base_quantity * new.cost_base_unit_snapshot) * (1 + v_factor_total / 100), 8);
      new.line_total := round(new.sale_total_precise, 2);
      new.profit_unit_precise := round((new.sale_total_precise - new.cost_total_precise) / new.delivered_base_quantity, 8);
      new.profit_total_precise := round(new.sale_total_precise - new.cost_total_precise, 8);
    end if;
  end if;

  return new;
end;
$$;

create or replace function public.recalculate_qb_receipt_totals(p_receipt_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_receipt public.qb_receipts%rowtype;
  v_cost numeric(20, 8);
  v_sale numeric(20, 8);
  v_profit numeric(20, 8);
begin
  select * into v_receipt from public.qb_receipts where id = p_receipt_id for update;
  if not found then raise exception 'QB_RECEIPT_NOT_FOUND'; end if;
  if v_receipt.pricing_mode = 'legacy' then
    perform public.recalculate_qb_receipt_totals_legacy(p_receipt_id);
    return;
  end if;
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin', 'administrador', 'supervisor'), false) then
    raise exception 'QB_RECEIPT_ADMIN_REQUIRED';
  end if;
  if v_receipt.status <> 'borrador' then raise exception 'QB_RECEIPT_REQUIRES_DRAFT'; end if;
  perform set_config('qb.line_pricing_write', 'enabled', true);

  update public.qb_receipt_lines line set
    cost_total_precise = case
      when line.cost_total_input_precise is not null then line.cost_total_input_precise
      when line.cost_base_unit_snapshot is null then null
      else round(line.delivered_base_quantity * line.cost_base_unit_snapshot, 8)
    end,
    profit_unit_precise = case
      when line.cost_base_unit_snapshot is null then null
      when line.order_input_mode = 'amount_bs' then round(line.fixed_line_amount / line.delivered_base_quantity - line.cost_base_unit_snapshot, 8)
      else round(line.cost_base_unit_snapshot * (
        line.distance_factor_percent + line.exigency_factor_percent
        + line.weather_factor_percent + line.extraordinary_factor_percent
      ) / 100, 8)
    end,
    sale_total_precise = case
      when line.order_input_mode = 'amount_bs' then line.fixed_line_amount
      when line.sale_price_independent_snapshot and line.base_price_used is null then null
      when line.sale_price_independent_snapshot then round(
        line.delivered_base_quantity * public.qb_compound_unit_price(
          line.base_price_used, line.distance_factor_percent, line.exigency_factor_percent,
          line.weather_factor_percent, line.extraordinary_factor_percent
        ), 8)
      when line.cost_base_unit_snapshot is null then null
      when line.cost_total_input_precise is not null then round(
        line.cost_total_input_precise * (1 + (
          line.distance_factor_percent + line.exigency_factor_percent
          + line.weather_factor_percent + line.extraordinary_factor_percent
        ) / 100), 8)
      else round(
        line.delivered_base_quantity * line.cost_base_unit_snapshot * (1 + (
          line.distance_factor_percent + line.exigency_factor_percent
          + line.weather_factor_percent + line.extraordinary_factor_percent
        ) / 100), 8)
    end,
    final_unit_price = case
      when line.order_input_mode = 'amount_bs' then line.final_unit_price
      when line.sale_price_independent_snapshot and line.base_price_used is null then null
      when line.sale_price_independent_snapshot then
        public.qb_compound_unit_price(
          line.base_price_used, line.distance_factor_percent, line.exigency_factor_percent,
          line.weather_factor_percent, line.extraordinary_factor_percent
        )
      when line.cost_base_unit_snapshot is null then null
      else round(line.cost_base_unit_snapshot * (1 + (
        line.distance_factor_percent + line.exigency_factor_percent
        + line.weather_factor_percent + line.extraordinary_factor_percent
      ) / 100), 4)
    end,
    line_total = case
      when line.order_input_mode = 'amount_bs' then line.fixed_line_amount
      when line.sale_price_independent_snapshot and line.base_price_used is null then null
      when line.sale_price_independent_snapshot then round(
        line.delivered_base_quantity * public.qb_compound_unit_price(
          line.base_price_used, line.distance_factor_percent, line.exigency_factor_percent,
          line.weather_factor_percent, line.extraordinary_factor_percent
        ), 2)
      when line.cost_base_unit_snapshot is null then null
      when line.cost_total_input_precise is not null then round(
        line.cost_total_input_precise * (1 + (
          line.distance_factor_percent + line.exigency_factor_percent
          + line.weather_factor_percent + line.extraordinary_factor_percent
        ) / 100), 2)
      else round(
        line.delivered_base_quantity * line.cost_base_unit_snapshot * (1 + (
          line.distance_factor_percent + line.exigency_factor_percent
          + line.weather_factor_percent + line.extraordinary_factor_percent
        ) / 100), 2)
    end,
    base_price_used = case
      when line.sale_price_independent_snapshot then line.base_price_used
      when line.order_input_mode = 'amount_bs' then line.base_price_used
      else round(line.cost_base_unit_snapshot, 4)
    end
  where line.receipt_id = p_receipt_id;

  update public.qb_receipt_lines line set
    profit_unit_precise = case
      when (line.sale_price_independent_snapshot or line.cost_total_input_precise is not null)
           and line.order_input_mode <> 'amount_bs'
           and line.sale_total_precise is not null
           and line.cost_total_precise is not null
        then round((line.sale_total_precise - line.cost_total_precise) / nullif(line.delivered_base_quantity, 0), 8)
      else line.profit_unit_precise
    end,
    profit_total_precise = case
      when line.sale_total_precise is null or line.cost_total_precise is null then null
      else round(line.sale_total_precise - line.cost_total_precise, 8)
    end
  where line.receipt_id = p_receipt_id;

  select sum(cost_total_precise), sum(sale_total_precise), sum(profit_total_precise)
    into v_cost, v_sale, v_profit
    from public.qb_receipt_lines
   where receipt_id = p_receipt_id;

  if exists(
    select 1 from public.qb_receipt_lines
     where receipt_id = p_receipt_id
       and (cost_total_precise is null or sale_total_precise is null)
  ) then
    v_cost := null; v_sale := null; v_profit := null;
  end if;

  update public.qb_receipts set
    cost_total_precise = v_cost,
    sale_total_precise = v_sale,
    profit_total_precise = v_profit,
    subtotal_amount = coalesce(round(v_cost, 2), 0),
    total_amount = coalesce(round(v_sale, 2), 0),
    surcharge_amount = coalesce(round(v_profit, 2), 0),
    factor_total_percent = 0,
    calculated_by = auth.uid(),
    calculated_at = now(),
    summary_snapshot = jsonb_build_object(
      'pricing_mode', 'line_cost_markup',
      'cost_total', v_cost,
      'sale_total', v_sale,
      'profit_total', v_profit,
      'sale_policy', 'catalog_price_snapshot_independent_of_cost',
      'has_pending_costs', exists(
        select 1 from public.qb_receipt_lines
         where receipt_id = p_receipt_id and cost_total_precise is null
      ),
      'non_fiscal', true
    )
  where id = p_receipt_id;
end;
$$;

create or replace function public.get_qb_receipt_lines_fifo_context(p_receipts uuid[])
returns table(
  line_id uuid,
  warehouse_base_quantity numeric,
  external_base_quantity numeric,
  fifo_known_quantity numeric,
  fifo_known_total_cost numeric,
  fifo_unknown_quantity numeric,
  fifo_lot_count integer,
  fifo_lots_summary text,
  previous_purchase_cost_value numeric,
  previous_purchase_cost_unit_symbol text,
  previous_manual_cost_value numeric,
  previous_manual_cost_unit_symbol text
)
language plpgsql
stable
security definer
set search_path = pg_catalog
as $$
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
    left join public.qb_order_preparation_items physical_prep on physical_prep.id = l.preparation_item_id
    left join public.qb_order_items physical_order on physical_order.id = physical_prep.order_item_id
    left join public.qb_units inv_u
      on inv_u.id = coalesce(physical_order.physical_inventory_unit_id, pus.base_inventory_unit_id, pus.inventory_unit_id, pus.base_unit_id)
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
            and (coalesce(c.unit_cost, lot.unit_cost) > 0 or (coalesce(c.unit_cost, lot.unit_cost) = 0 and c.physical_inventory_unit_id is not null))
        ),
        0
      ) as known_qty,
      coalesce(
        sum(round(c.quantity_consumed * coalesce(c.unit_cost, lot.unit_cost), 8)) filter (
          where c.cost_status = 'known'
            and c.total_cost is not null
            and coalesce(c.unit_cost, lot.unit_cost) is not null
            and (coalesce(c.unit_cost, lot.unit_cost) > 0 or (coalesce(c.unit_cost, lot.unit_cost) = 0 and c.physical_inventory_unit_id is not null))
        ),
        0
      ) as known_cost,
      coalesce(
        sum(c.quantity_consumed) filter (
          where c.cost_status <> 'known'
            or c.total_cost is null
            or coalesce(c.unit_cost, lot.unit_cost) is null
            or (coalesce(c.unit_cost, lot.unit_cost) < 0 or (coalesce(c.unit_cost, lot.unit_cost) = 0 and c.physical_inventory_unit_id is null))
        ),
        0
      ) as unknown_qty,
      count(distinct c.lot_id) filter (
        where c.cost_status = 'known'
          and c.total_cost is not null
          and coalesce(c.unit_cost, lot.unit_cost) is not null
          and (coalesce(c.unit_cost, lot.unit_cost) > 0 or (coalesce(c.unit_cost, lot.unit_cost) = 0 and c.physical_inventory_unit_id is not null))
      )::integer as lot_count,
      string_agg(
        case
          when c.cost_status = 'known'
               and c.total_cost is not null
               and coalesce(c.unit_cost, lot.unit_cost) is not null
               and (coalesce(c.unit_cost, lot.unit_cost) > 0 or (coalesce(c.unit_cost, lot.unit_cost) = 0 and c.physical_inventory_unit_id is not null))
            then trim_scale(round(c.quantity_consumed, 4))::text
              || ' ' || coalesce(tl.inventory_unit_symbol, tl.base_unit_symbol)
              || ' × Bs '
              || case
                   when round(coalesce(c.unit_cost, lot.unit_cost), 4) <> round(coalesce(c.unit_cost, lot.unit_cost), 2)
                     then to_char(round(coalesce(c.unit_cost, lot.unit_cost), 4), 'FM999999990.0099')
                   else to_char(round(coalesce(c.unit_cost, lot.unit_cost), 2), 'FM999999990.00')
                 end
              || coalesce(' (lote ' || to_char(lot.received_at at time zone 'America/La_Paz', 'DD/MM/YYYY') || ')', '')
          else trim_scale(round(c.quantity_consumed, 4))::text
            || ' ' || coalesce(tl.inventory_unit_symbol, tl.base_unit_symbol)
            || ' × Sin costo'
            || coalesce(' (lote ' || to_char(lot.received_at at time zone 'America/La_Paz', 'DD/MM/YYYY') || ')', '')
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
$$;

-- ============================================================================
-- 10. Optional cost-unit metadata on set_qb_receipt_line_pricing
--     and override_qb_receipt_fifo_cost
-- ============================================================================

create or replace function public.set_qb_receipt_line_pricing(p_receipt_id uuid, p_lines jsonb)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_line jsonb;
  v_id uuid;
  v_existing public.qb_receipt_lines%rowtype;
  v_cost numeric;
  v_total numeric;
  v_dist numeric;
  v_exig numeric;
  v_weather numeric;
  v_extra numeric;
  v_note text;
  v_basis text;
  v_rate numeric;
  v_ref_unit_id uuid;
  v_ref_symbol text;
  v_ref_factor numeric;
  v_cost_qty numeric;
  v_count integer := 0;
  v_keep_fifo boolean;
  v_keep_purchase_ref boolean;
begin
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin', 'administrador'), false) then
    raise exception 'QB_RECEIPT_ADMIN_WRITE_REQUIRED' using errcode = '42501';
  end if;
  if not exists (
    select 1 from public.qb_receipts
     where id = p_receipt_id and status = 'borrador' and pricing_mode = 'line_cost_markup'
     for update
  ) then
    raise exception 'QB_LINE_PRICING_REQUIRES_DRAFT';
  end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' then
    raise exception 'QB_LINE_PRICING_INVALID_LINES';
  end if;

  perform set_config('qb.line_pricing_write', 'enabled', true);

  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_id := (v_line ->> 'line_id')::uuid;
    v_cost := nullif(trim(v_line ->> 'cost_base_unit'), '')::numeric;
    v_total := nullif(trim(v_line ->> 'cost_total_input'), '')::numeric;
    v_dist := (v_line ->> 'distance_factor_percent')::numeric;
    v_exig := (v_line ->> 'exigency_factor_percent')::numeric;
    v_weather := (v_line ->> 'weather_factor_percent')::numeric;
    v_extra := (v_line ->> 'extraordinary_factor_percent')::numeric;
    v_note := nullif(trim(coalesce(v_line ->> 'notes', '')), '');
    v_basis := nullif(trim(coalesce(v_line ->> 'cost_basis', '')), '');
    v_rate := nullif(trim(coalesce(v_line ->> 'cost_rate', '')), '')::numeric;
    v_ref_unit_id := nullif(trim(coalesce(v_line ->> 'cost_reference_unit_id', '')), '')::uuid;
    v_ref_symbol := nullif(trim(coalesce(v_line ->> 'cost_reference_unit_symbol', '')), '');
    v_ref_factor := nullif(trim(coalesce(v_line ->> 'cost_reference_factor_to_kg', '')), '')::numeric;
    v_cost_qty := nullif(trim(coalesce(v_line ->> 'cost_quantity', '')), '')::numeric;

    if (v_cost is not null and (v_cost::text in ('NaN', 'Infinity', '-Infinity') or v_cost < 0 or v_cost > 99999999))
      or (v_total is not null and (v_total::text in ('NaN', 'Infinity', '-Infinity') or v_total < 0 or v_total > 999999999999))
      or v_dist is null or v_exig is null or v_weather is null or v_extra is null
      or v_dist::text in ('NaN', 'Infinity', '-Infinity')
      or v_exig::text in ('NaN', 'Infinity', '-Infinity')
      or v_weather::text in ('NaN', 'Infinity', '-Infinity')
      or v_extra::text in ('NaN', 'Infinity', '-Infinity')
      or least(v_dist, v_exig, v_weather, v_extra) < 0
      or greatest(v_dist, v_exig, v_weather, v_extra) > 1000
      or v_dist <> round(v_dist, 3) or v_exig <> round(v_exig, 3)
      or v_weather <> round(v_weather, 3) or v_extra <> round(v_extra, 3)
      or length(coalesce(v_note, '')) > 500 then
      raise exception 'QB_LINE_PRICING_INVALID_VALUE';
    end if;

    select * into v_existing
      from public.qb_receipt_lines
     where id = v_id and receipt_id = p_receipt_id
     for update;
    if not found then
      raise exception 'QB_LINE_PRICING_LINE_NOT_FOUND';
    end if;

    if v_existing.order_input_mode = 'amount_bs'
       and (v_dist + v_exig + v_weather + v_extra) <> 0 then
      raise exception 'QB_AMOUNT_RECEIPT_FIXED_SALE';
    end if;

    if v_cost is null then
      raise exception 'Indica una tarifa de costo en la unidad de la línea.';
    end if;

    -- Keep existing FIFO cost unless explicit override RPC is used.
    if v_existing.cost_source = 'fifo' and v_existing.cost_base_unit_snapshot is not null then
      if round(v_cost, 8) <> round(v_existing.cost_base_unit_snapshot, 8) then
        raise exception 'QB_FIFO_COST_OVERRIDE_REQUIRES_EXPLICIT_ACTION: La tarifa calculada por FIFO no puede modificarse directamente en la tabla. Usa la acción de corrección excepcional con motivo de auditoría.'
          using errcode = '42500';
      end if;
      v_keep_fifo := true;
      v_keep_purchase_ref := false;
    elsif v_existing.cost_source = 'purchase_reference'
          and v_existing.cost_base_unit_snapshot is not null
          and round(v_cost, 8) = round(v_existing.cost_base_unit_snapshot, 8) then
      v_keep_fifo := false;
      v_keep_purchase_ref := true;
    else
      v_keep_fifo := false;
      v_keep_purchase_ref := false;
    end if;

    if v_basis is not null then
      if v_basis not in ('commercial_unit', 'actual_weight')
         or v_rate is null or v_rate <= 0
         or v_ref_symbol is null
         or v_cost_qty is null or v_cost_qty <= 0 then
        v_basis := null;
      elsif v_basis = 'commercial_unit' then
        v_ref_unit_id := null;
        v_ref_factor := null;
      elsif v_basis = 'actual_weight' and (v_ref_unit_id is null or v_ref_factor is null or v_ref_factor <= 0) then
        v_basis := null;
      end if;
    end if;

    update public.qb_receipt_lines set
      receipt_cost_saved_at = clock_timestamp(),
      sale_price_independent_snapshot = false,
      cost_rule_id = null,
      cost_basis_snapshot = case
        when v_keep_fifo then null
        when v_keep_purchase_ref then v_existing.cost_basis_snapshot
        when v_basis is not null then v_basis
        else null
      end,
      cost_rate_snapshot = case
        when v_keep_fifo then null
        when v_keep_purchase_ref then v_existing.cost_rate_snapshot
        when v_basis is not null then round(v_rate, 8)
        else null
      end,
      cost_reference_unit_id_snapshot = case
        when v_keep_fifo then null
        when v_keep_purchase_ref then v_existing.cost_reference_unit_id_snapshot
        when v_basis = 'actual_weight' then v_ref_unit_id
        else null
      end,
      cost_reference_unit_symbol_snapshot = case
        when v_keep_fifo then null
        when v_keep_purchase_ref then v_existing.cost_reference_unit_symbol_snapshot
        when v_basis is not null then v_ref_symbol
        else null
      end,
      cost_reference_factor_to_kg_snapshot = case
        when v_keep_fifo then null
        when v_keep_purchase_ref then v_existing.cost_reference_factor_to_kg_snapshot
        when v_basis = 'actual_weight' then v_ref_factor
        else null
      end,
      cost_quantity_snapshot = case
        when v_keep_fifo then null
        when v_keep_purchase_ref then v_existing.cost_quantity_snapshot
        when v_basis is not null then v_cost_qty
        else null
      end,
      cost_rule_snapshot = case
        when v_keep_fifo then null
        when v_keep_purchase_ref then v_existing.cost_rule_snapshot
        when v_basis is not null then jsonb_build_object(
          'kind', 'manual_cost_unit_entry',
          'basis', v_basis,
          'rate', round(v_rate, 8),
          'unit_symbol', v_ref_symbol,
          'quantity', v_cost_qty
        )
        else null
      end,
      cost_calculation_status = case
        when v_keep_fifo then 'ready'
        when v_keep_purchase_ref then 'ready'
        else 'manual_override'
      end,
      cost_base_unit_snapshot = case
        when v_keep_fifo then v_existing.cost_base_unit_snapshot
        when v_keep_purchase_ref then v_existing.cost_base_unit_snapshot
        else round(v_cost, 8)
      end,
      cost_total_input_precise = case
        when v_keep_fifo then v_existing.cost_total_input_precise
        when v_keep_purchase_ref then v_existing.cost_total_input_precise
        when v_total is not null then round(v_total, 8)
        else null
      end,
      cost_source = case
        when v_keep_fifo then 'fifo'
        when v_keep_purchase_ref then 'purchase_reference'
        else 'manual'
      end,
      distance_factor_percent = v_dist,
      exigency_factor_percent = v_exig,
      weather_factor_percent = v_weather,
      extraordinary_factor_percent = v_extra,
      notes = v_note
    where id = v_id and receipt_id = p_receipt_id;

    v_count := v_count + 1;
  end loop;

  perform public.recalculate_qb_receipt_totals(p_receipt_id);

  insert into public.qb_receipt_events(receipt_id, event_type, metadata, created_by)
  values (
    p_receipt_id,
    'lineas_editadas',
    jsonb_build_object('line_count', v_count, 'pricing_mode', 'line_cost_markup'),
    auth.uid()
  );

  return p_receipt_id;
end;
$$;

commit;
