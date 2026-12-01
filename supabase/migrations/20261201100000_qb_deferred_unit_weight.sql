begin;

-- A non-weight commercial unit can be ordered for a weight-inventoried
-- product only when the product explicitly captures actual weight. No
-- commercial-to-physical factor is fabricated or stored.
alter table public.qb_order_items
  add column if not exists physical_measurement_required boolean not null default false;
alter table public.qb_order_items alter column base_quantity drop not null;
alter table public.qb_order_items alter column conversion_factor_to_base drop not null;
alter table public.qb_order_items drop constraint if exists qb_order_items_base_quantity_check;
alter table public.qb_order_items drop constraint if exists qb_order_items_factor_check;
alter table public.qb_order_items drop constraint if exists qb_order_items_physical_basis_check;
alter table public.qb_order_items add constraint qb_order_items_physical_basis_check check (
  (physical_measurement_required and base_quantity is null and conversion_factor_to_base is null
    and conversion_snapshot_id is null)
  or (not physical_measurement_required and base_quantity > 0 and conversion_factor_to_base > 0)
);

alter table public.qb_order_preparation_items
  add column if not exists physical_measurement_required boolean not null default false;
alter table public.qb_order_preparation_items alter column requested_base_quantity drop not null;
alter table public.qb_order_preparation_items alter column actual_base_quantity drop not null;
alter table public.qb_order_preparation_items drop constraint if exists qb_order_preparation_items_requested_base_quantity_check;
alter table public.qb_order_preparation_items drop constraint if exists qb_order_preparation_items_actual_base_quantity_check;
alter table public.qb_order_preparation_items drop constraint if exists qb_order_preparation_items_actual_source_check;
alter table public.qb_order_preparation_items drop constraint if exists qb_preparation_physical_basis_check;
alter table public.qb_order_preparation_items drop constraint if exists qb_preparation_actual_physical_basis_check;
alter table public.qb_order_preparation_items add constraint qb_preparation_physical_basis_check check (
  (physical_measurement_required and requested_base_quantity is null)
  or (not physical_measurement_required and requested_base_quantity > 0)
);
alter table public.qb_order_preparation_items add constraint qb_preparation_actual_physical_basis_check check (
  (physical_measurement_required and (actual_base_quantity is null or actual_base_quantity >= 0))
  or (not physical_measurement_required and actual_base_quantity >= 0)
);
alter table public.qb_order_preparation_items add constraint qb_order_preparation_items_actual_source_check check (
  (status = 'no_disponible' and actual_quantity = 0 and coalesce(actual_base_quantity,0) = 0
    and actual_allowed_unit_id is null and actual_source_kind is null and actual_source_unit_id is null
    and actual_product_presentation_id is null and actual_base_unit_id is null and conversion_factor_to_base is null)
  or (status in ('completo','parcial') and actual_quantity > 0 and actual_allowed_unit_id is not null
    and actual_base_unit_id is not null and
    ((physical_measurement_required and conversion_factor_to_base is null
        and ((actual_base_quantity is null and actual_weight_kg is null)
          or (actual_base_quantity > 0 and actual_weight_kg > 0)))
      or (not physical_measurement_required and actual_base_quantity > 0 and conversion_factor_to_base > 0))
    and ((actual_source_kind='universal_unit' and actual_source_unit_id is not null and actual_product_presentation_id is null)
      or (actual_source_kind='product_presentation' and actual_source_unit_id is null and actual_product_presentation_id is not null)))
);

alter table public.qb_order_delivery_items
  add column if not exists physical_measurement_required boolean not null default false;
alter table public.qb_order_delivery_items alter column conversion_factor_to_base drop not null;
alter table public.qb_order_delivery_items drop constraint if exists qb_order_delivery_items_factor_check;
alter table public.qb_order_delivery_items drop constraint if exists qb_delivery_physical_basis_check;
alter table public.qb_order_delivery_items add constraint qb_delivery_physical_basis_check check (
  (physical_measurement_required and conversion_factor_to_base is null)
  or (not physical_measurement_required and conversion_factor_to_base > 0)
);

alter table public.qb_receipt_lines
  add column if not exists physical_measurement_required boolean not null default false;
alter table public.qb_receipt_lines drop constraint if exists qb_receipt_commercial_quantity_snapshot_check;
alter table public.qb_receipt_lines add constraint qb_receipt_commercial_quantity_snapshot_check check (
  (commercial_quantity_snapshot is null and commercial_unit_label_snapshot is null
    and commercial_conversion_factor_snapshot is null)
  or (commercial_quantity_snapshot is not null and commercial_quantity_snapshot >= 0
    and commercial_unit_label_snapshot is not null and length(trim(commercial_unit_label_snapshot)) > 0
    and ((physical_measurement_required and commercial_conversion_factor_snapshot is null)
      or (not physical_measurement_required and commercial_conversion_factor_snapshot is not null
        and commercial_conversion_factor_snapshot > 0)))
);

create or replace function private.align_qb_receipt_weight_pricing_unit()
returns trigger language plpgsql security definer set search_path=pg_catalog as $$
declare v_line record;
begin
  if not exists(select 1 from public.qb_receipts r
    where r.id=new.receipt_id and r.pricing_mode='line_cost_markup') then return new; end if;
  select d.delivered_quantity,d.delivered_base_quantity,i.source_label,i.base_unit_id,i.base_unit_symbol,
    i.conversion_factor_to_base,i.conversion_snapshot_id,i.physical_measurement_required,
    d.actual_weight_kg,d.actual_weight_value,d.actual_weight_unit_id,d.actual_weight_factor_to_kg
  into v_line
  from public.qb_order_preparation_items p
  join public.qb_order_items i on i.id=p.order_item_id
  join public.qb_order_delivery_items d on d.order_item_id=i.id and d.preparation_item_id=p.id
  where p.id=new.preparation_item_id and i.product_id=new.product_id and i.order_input_mode='quantity';
  if found and v_line.delivered_quantity>0 then
    if v_line.physical_measurement_required then
      if v_line.actual_weight_kg is null or v_line.actual_weight_kg<=0 then
        raise exception 'Registra un peso físico válido antes de crear el recibo de esta línea.';
      end if;
      new.delivered_base_quantity := v_line.delivered_base_quantity;
      new.base_unit_id := v_line.base_unit_id;
      new.base_unit_symbol := v_line.base_unit_symbol;
      new.visible_unit_label := v_line.source_label;
      -- Keep the sale-price unit from receipt creation; the physical base is
      -- used only for inventory, FIFO and weight-based cost references.
      new.conversion_snapshot_id := null;
      new.commercial_quantity_snapshot := v_line.delivered_quantity;
      new.commercial_unit_label_snapshot := v_line.source_label;
      new.commercial_conversion_factor_snapshot := null;
      new.physical_measurement_required := true;
      new.actual_weight_kg := v_line.actual_weight_kg;
      new.actual_weight_value := v_line.actual_weight_value;
      new.actual_weight_unit_id := v_line.actual_weight_unit_id;
      new.actual_weight_factor_to_kg := v_line.actual_weight_factor_to_kg;
    elsif v_line.conversion_factor_to_base>0 then
      new.delivered_base_quantity := round(v_line.delivered_quantity*v_line.conversion_factor_to_base,6);
      new.base_unit_id := v_line.base_unit_id;
      new.base_unit_symbol := v_line.base_unit_symbol;
      new.visible_unit_label := v_line.source_label;
      new.pricing_unit_id := v_line.base_unit_id;
      new.conversion_snapshot_id := v_line.conversion_snapshot_id;
      new.commercial_quantity_snapshot := v_line.delivered_quantity;
      new.commercial_unit_label_snapshot := v_line.source_label;
      new.commercial_conversion_factor_snapshot := v_line.conversion_factor_to_base;
      if new.cost_source='purchase_snapshot' and new.cost_base_unit_snapshot is not null then
        new.cost_total_input_precise := round(new.delivered_base_quantity*new.cost_base_unit_snapshot,8);
      end if;
    end if;
  end if;
  return new;
end;
$$;

create or replace function private.sync_qb_deferred_measurement_flags()
returns trigger language plpgsql security definer set search_path=pg_catalog as $$
declare v_required boolean;
begin
  select i.physical_measurement_required into v_required
  from public.qb_order_items i
  where i.id = coalesce(new.order_item_id, new.id);
  if tg_table_name = 'qb_order_items' then
    new.physical_measurement_required := coalesce(new.physical_measurement_required,false);
  elsif v_required is not null then
    new.physical_measurement_required := v_required;
  end if;
  return new;
end;
$$;

-- Propagate the immutable order-line classification to operational snapshots.
drop trigger if exists qb_preparation_deferred_measurement_flag on public.qb_order_preparation_items;
create trigger qb_preparation_deferred_measurement_flag before insert or update of order_item_id
on public.qb_order_preparation_items for each row execute function private.sync_qb_deferred_measurement_flags();
drop trigger if exists qb_delivery_deferred_measurement_flag on public.qb_order_delivery_items;
create trigger qb_delivery_deferred_measurement_flag before insert or update of order_item_id
on public.qb_order_delivery_items for each row execute function private.sync_qb_deferred_measurement_flags();

-- Evolve the already-installed internal order writer in place. The sole new
-- accepted cross-dimension case is a count unit -> weight base on products
-- configured to capture actual weight. Such lines receive NULL base quantity
-- and NULL conversion factor until a real measurement is saved.
do $$
declare
  v_sig regprocedure := 'private.insert_qb_internal_catalog_order(text,uuid,uuid,text,text,text,text,text,text,text,text,jsonb,text)'::regprocedure;
  v_def text := pg_get_functiondef(v_sig);
  v_old text;
  v_new text;
begin
  v_old := '        and unit.dimension_id = v_base_unit.dimension_id;';
  v_new := '        and unit.is_active = true;';
  if position(v_old in v_def) = 0 then
    if position(v_new in v_def) = 0 then raise exception 'No se reconoce la consulta de unidad del escritor interno; no se aplicó el cambio.'; end if;
  else
    v_def := replace(v_def,v_old,v_new);
  end if;

  v_old := '      v_factor := v_source_unit.conversion_factor_to_base / v_base_unit.conversion_factor_to_base;';
  v_new := $patch$
      if v_source_unit.dimension_id is distinct from v_base_unit.dimension_id then
        if not exists (
          select 1 from public.products product
          join public.qb_product_unit_settings settings on settings.product_id=product.id
          join public.qb_units base on base.id=settings.base_unit_id
          join public.qb_unit_dimensions base_dimension on base_dimension.id=base.dimension_id
          join public.qb_unit_dimensions source_dimension on source_dimension.id=v_source_unit.dimension_id
          where product.id=v_product.id and product.controls_actual_weight
            and base_dimension.code='peso' and source_dimension.code='unidad'
        ) then raise exception 'La unidad comercial no tiene equivalencia física confiable; configura una medición real para este producto.'; end if;
        insert into public.qb_order_items (
          order_id,product_id,allowed_unit_id,source_kind,source_unit_id,source_label,requested_quantity,
          base_unit_id,base_unit_symbol,base_quantity,conversion_factor_to_base,customer_notes,sort_order,
          physical_measurement_required
        ) values (v_order_id,v_product.id,v_allowed.id,'universal_unit',v_source_unit.id,v_source_unit.symbol,
          v_quantity,v_base_unit.id,v_base_unit.symbol,null,null,
          nullif(trim(coalesce(v_item->>'notes','')),''),v_sort_order,true) returning id into v_item_id;
        continue;
      end if;
      v_factor := v_source_unit.conversion_factor_to_base / v_base_unit.conversion_factor_to_base;
  $patch$;
  if position('if v_source_unit.dimension_id is distinct from v_base_unit.dimension_id then' in v_def)=0 then
    if position(v_old in v_def) = 0 then
      raise exception 'No se encontró el bloque exacto de conversión de pedido; no se aplicó el cambio.';
    end if;
    v_def := replace(v_def,v_old,v_new);
  end if;
  execute v_def;
end;
$$;

-- Pass the classification through the existing operational read projection.
create or replace view public.qb_operational_order_items with (security_barrier=true) as
select i.id,i.order_id,i.product_id,i.allowed_unit_id,i.source_kind,i.source_unit_id,i.product_presentation_id,
 i.source_label,i.requested_quantity,i.base_unit_id,i.base_unit_symbol,i.base_quantity,
 i.conversion_factor_to_base,i.conversion_snapshot_id,i.customer_notes,i.sort_order,i.created_at,i.updated_at,
 i.order_input_mode,i.estimated_requested_quantity,i.estimated_base_quantity,i.row_version,i.physical_measurement_required
from public.qb_order_items i
where public.current_user_role() in ('admin','administrador','inventario','entregador','supervisor')
  or exists(select 1 from public.qb_orders o where o.id=i.order_id and o.customer_account_id=auth.uid());
revoke all on public.qb_operational_order_items from public,anon;
grant select on public.qb_operational_order_items to authenticated;

-- The existing preparation writer stores no physical quantity for an
-- unmeasured commercial unit. The weight-aware wrapper replaces it with the
-- measured base quantity atomically after validating the selected weight unit.
do $$
declare
  v_sig regprocedure := 'public.save_qb_matrix_preparation_item_with_weight(uuid,integer,numeric,boolean,numeric,text,text)'::regprocedure;
  v_def text := pg_get_functiondef(v_sig);
  v_old text := 'set actual_weight_kg = p_actual_weight_kg';
  v_new text := 'set actual_weight_kg = p_actual_weight_kg,' || E'\n' ||
    '      actual_base_quantity = case when physical_measurement_required and p_actual_weight_kg > 0 then (' || E'\n' ||
    '        select round(p_actual_weight_kg / unit.conversion_factor_to_base,6)' || E'\n' ||
    '        from public.qb_order_items oi join public.qb_units unit on unit.id=oi.base_unit_id' || E'\n' ||
    '        where oi.id=p_order_item_id and unit.is_active' || E'\n' ||
    '      ) else actual_base_quantity end';
begin
  if position(v_new in v_def)=0 then
    if position(v_old in v_def)=0 then raise exception 'No se encontró el punto de escritura de medición en Preparación.'; end if;
    execute replace(v_def,v_old,v_new);
  end if;
end;
$$;

-- Until a measurement is supplied the delivery draft stores physical quantity
-- zero. Its save RPC replaces zero with the validated measured weight before
-- confirmation; the confirmation function remains the final safety gate.
do $$
declare
  v_sig regprocedure := 'public.save_qb_matrix_delivery_item_finalization_v1(uuid,integer,numeric,numeric,boolean,text,text)'::regprocedure;
  v_def text := pg_get_functiondef(v_sig);
  v_old text;
  v_new text;
begin
  v_old := 'externally_sourced_base_quantity = round(p_externally_sourced_quantity * conversion_factor_to_base, 6),';
  v_new := 'externally_sourced_base_quantity = case when v_order_item.physical_measurement_required then 0 else round(p_externally_sourced_quantity * conversion_factor_to_base, 6) end,';
  if position(v_new in v_def)=0 then
    if position(v_old in v_def)=0 then raise exception 'No se encontró cálculo de abastecimiento externo para adaptar.'; end if;
    v_def := replace(v_def,v_old,v_new);
  end if;
  v_old := 'delivered_base_quantity = round(p_delivered_quantity * conversion_factor_to_base, 6),';
  v_new := 'delivered_base_quantity = case when v_order_item.physical_measurement_required then 0 else round(p_delivered_quantity * conversion_factor_to_base, 6) end,';
  if position(v_new in v_def)=0 then
    if position(v_old in v_def)=0 then raise exception 'No se encontró cálculo físico de entrega para adaptar.'; end if;
    v_def := replace(v_def,v_old,v_new);
  end if;
  v_old := 'v_preparation_item.actual_base_quantity';
  v_new := 'coalesce(v_preparation_item.actual_base_quantity,0)';
  if position(v_new in v_def)=0 then
    if position(v_old in v_def)=0 then raise exception 'No se encontró snapshot de preparación para Entrega.'; end if;
    v_def := replace(v_def,v_old,v_new);
  end if;
  execute v_def;
end;
$$;

-- A saved preparation measurement is the default delivery measurement. A new
-- delivery measurement, if entered, is still the authoritative snapshot.
do $$
declare
  v_sig regprocedure := 'public.save_qb_matrix_delivery_item_with_weight_v2(uuid,integer,numeric,numeric,boolean,numeric,text,text)'::regprocedure;
  v_def text := pg_get_functiondef(v_sig);
  v_old text := 'v_effective_weight := p_actual_weight_kg;';
  v_new text := 'v_effective_weight := case when exists(select 1 from public.qb_order_items oi where oi.id=p_order_item_id and oi.physical_measurement_required)' || E'\n' ||
    '    then coalesce(p_actual_weight_kg,v_preparation_item.actual_weight_kg) else p_actual_weight_kg end;';
begin
  if position(v_new in v_def)=0 then
    if position(v_old in v_def)=0 then raise exception 'No se encontró selección de peso en Entrega.'; end if;
    execute replace(v_def,v_old,v_new);
  end if;
end;
$$;

-- Deferred-measurement orders never classify commercial quantity as a source
-- split. Warehouse vs. pending is derived from the measured physical base at
-- confirmation, where current stock and FIFO are locked.
do $$
declare
  v_sig regprocedure := 'public.save_qb_matrix_delivery_origin_with_unit(uuid,integer,numeric,numeric,boolean,numeric,text,text,numeric,numeric,numeric,numeric,boolean,text)'::regprocedure;
  v_def text := pg_get_functiondef(v_sig);
  v_old text;
  v_new text;
  v_pos integer;
  v_close integer;
  v_prefix_length integer;
  v_end integer;
  v_expr text;
begin
  v_old := 'if v_order_item.conversion_factor_to_base <= 0 then raise exception ''La unidad física de la línea no tiene una conversión válida.''; end if;';
  v_new := 'if not v_order_item.physical_measurement_required and v_order_item.conversion_factor_to_base <= 0 then raise exception ''La unidad física de la línea no tiene una conversión válida.''; end if;';
  if position(v_new in v_def)=0 then
    if position(v_old in v_def)=0 then raise exception 'No se encontró guardia de conversión en Entrega.'; end if;
    v_def := replace(v_def,v_old,v_new);
  end if;
  v_old := 'v_external_legacy := greatest(';
  v_new := 'if v_order_item.physical_measurement_required then' || E'\n' ||
    '    v_external_legacy := 0;' || E'\n' || '  else' || E'\n' ||
    '  v_external_legacy := greatest(';
  if position(v_new in v_def)=0 then
    if position(v_old in v_def)=0 then raise exception 'No se encontró distribución legada de Entrega.'; end if;
    v_def := replace(v_def,v_old,v_new);
    v_pos := strpos(v_def,'v_external_legacy := greatest(');
    v_close := strpos(substring(v_def from v_pos),'  );');
    if v_pos=0 or v_close=0 then raise exception 'No se encontró cierre de distribución legada de Entrega.'; end if;
    v_prefix_length := v_pos + v_close + length('  );') - 2;
    v_def := substring(v_def from 1 for v_prefix_length) || chr(13) || chr(10) || '  end if;' || substring(v_def from v_prefix_length+1);
  end if;
  -- The legacy compatibility field is not the commercial quantity on a
  -- deferred-weight line. Keep it at zero until physical measurement exists.
  v_pos := strpos(v_def,'externally_sourced_quantity=round(');
  if v_pos>0 and strpos(v_def,'externally_sourced_quantity=case when v_order_item.physical_measurement_required')=0 then
    v_close := strpos(substring(v_def from v_pos),',6)');
    if v_close=0 then raise exception 'No se encontró cierre de cantidad externa en Entrega.'; end if;
    v_end := v_pos + v_close + length(',6)') - 2;
    v_expr := substring(v_def from v_pos + length('externally_sourced_quantity=') for v_end-(v_pos + length('externally_sourced_quantity=')-1));
    v_new := 'externally_sourced_quantity=case when v_order_item.physical_measurement_required then 0 else ' || v_expr || ' end';
    v_def := substring(v_def from 1 for v_pos-1) || v_new || substring(v_def from v_end+1);
  elsif strpos(v_def,'externally_sourced_quantity=round(')=0 and strpos(v_def,'externally_sourced_quantity=case when v_order_item.physical_measurement_required')=0 then
    raise exception 'No se encontró cantidad externa compatible con peso diferido.';
  end if;
  execute v_def;
end;
$$;

-- Confirmation accepts only an explicit positive physical measurement for a
-- deferred line. Existing FIFO/reconciliation code then consumes exactly the
-- saved delivered_base_quantity in the product's physical base unit.
do $$
declare
  v_sig regprocedure := 'public.confirm_qb_matrix_delivery_finalization_v1(uuid,timestamptz,text)'::regprocedure;
  v_def text := pg_get_functiondef(v_sig);
  v_old text;
  v_new text;
begin
  v_old := 'or coalesce(oi.conversion_factor_to_base,0)<=0)';
  v_new := 'or (not oi.physical_measurement_required and coalesce(oi.conversion_factor_to_base,0)<=0)' || E'\n' ||
    '      or (oi.physical_measurement_required and (di.actual_weight_kg is null or di.actual_weight_kg<=0 or di.delivered_base_quantity<=0)))';
  if position(v_new in v_def)=0 then
    if position(v_old in v_def)=0 then raise exception 'No se encontró validación previa a la confirmación de Entrega.'; end if;
    v_def := replace(v_def,v_old,v_new);
  end if;
  v_old := 'select di.*,prep.preparation_id,oi.base_unit_symbol as requested_base_unit_symbol';
  v_new := 'select di.*,prep.preparation_id,oi.base_unit_symbol as requested_base_unit_symbol,oi.physical_measurement_required';
  if position(v_new in v_def)=0 then
    if position(v_old in v_def)=0 then raise exception 'No se encontró proyección de línea de Entrega.'; end if;
    v_def := replace(v_def,v_old,v_new);
  end if;
  v_old := 'externally_sourced_quantity=round(v_pending/v_line.conversion_factor_to_base,6)';
  v_new := 'externally_sourced_quantity=case when v_line.physical_measurement_required then 0 else round(v_pending/v_line.conversion_factor_to_base,6) end';
  if position(v_new in v_def)=0 then
    if position(v_old in v_def)=0 then raise exception 'No se encontró cálculo de residual de Entrega.'; end if;
    v_def := replace(v_def,v_old,v_new);
  end if;
  execute v_def;
end;
$$;

-- A delivery can be reopened and reconfirmed, leaving immutable movement
-- history for more than one confirmation version. Receipt creation must use
-- only the latest movement for each preparation line, otherwise it attempts
-- to create duplicate receipt lines for the same item.
do $$
declare
  v_sig regprocedure;
  v_def text;
  v_old text := 'join public.qb_order_delivery_movements movement on movement.preparation_item_id = item.id';
  v_new text := $join$
join lateral (
  select dm.*
  from public.qb_order_delivery_movements dm
  where dm.preparation_item_id = item.id
  order by dm.confirmation_version desc nulls last, dm.delivered_at desc, dm.id desc
  limit 1
) movement on true$join$;
  v_found boolean := false;
begin
  for v_sig in
    select candidate
    from unnest(array[
      to_regprocedure('public.create_qb_receipt_line_draft(uuid,uuid[])'),
      to_regprocedure('public.create_qb_receipt_draft(uuid,uuid[])')
    ]) candidate
    where candidate is not null
  loop
    v_found := true;
    v_def := pg_get_functiondef(v_sig);
    if position(v_new in v_def) = 0 then
      if position(v_old in v_def) = 0 then
        raise exception 'No se encontró el vínculo de movimientos de Entrega en %.', v_sig;
      end if;
      v_def := replace(v_def, v_old, v_new);
      execute v_def;
    end if;
  end loop;
  if not v_found then raise exception 'No se encontró ninguna función de creación de recibos QB.'; end if;
end;
$$;

-- The FIFO receipt context used to suppress a line whenever its preparation
-- item had more than one delivery movement. Reopen/reconfirm keeps immutable
-- history, so use the latest confirmation for the context as well.
do $$
declare
  v_sig regprocedure := 'public.get_qb_receipt_lines_fifo_context(uuid[])'::regprocedure;
  v_def text := pg_get_functiondef(v_sig);
  v_old text := $block$    ) dm on (
      select count(*) from public.qb_order_delivery_movements cnt
       where cnt.preparation_item_id = l.preparation_item_id
    ) = 1$block$;
  v_new text := '    ) dm on true';
  v_old_order text := 'order by m.created_at desc, m.id desc';
  v_new_order text := 'order by m.confirmation_version desc nulls last, m.delivered_at desc, m.id desc';
begin
  if position(v_old in v_def) > 0 then
    v_def := replace(v_def, v_old, v_new);
  elsif position(') dm on true' in v_def) = 0 then
    raise exception 'No se encontró la validación de unicidad del movimiento FIFO de recibo.';
  end if;
  if position(v_new_order in v_def) = 0 then
    if position(v_old_order in v_def) = 0 then
      raise exception 'No se encontró el orden de movimientos para el contexto FIFO del recibo.';
    end if;
    v_def := replace(v_def, v_old_order, v_new_order);
  end if;
  execute v_def;
end;
$$;

-- New receipt lines must snapshot FIFO from the latest delivery confirmation.
-- The historic trigger function rejected any preparation item with more than
-- one delivery movement, which is expected after an audited undo/reconfirm.
do $$
declare
  v_sig regprocedure := 'public.snapshot_fifo_cost_for_new_receipt_line()'::regprocedure;
  v_def text := pg_get_functiondef(v_sig);
  v_old_count text := 'if v_delivery_count <> 1 then';
  v_new_count text := 'if v_delivery_count = 0 then';
  v_old_select text := $select$  select *
    into v_delivery
    from public.qb_order_delivery_movements movement
   where movement.preparation_item_id = new.preparation_item_id;$select$;
  v_new_select text := $select$  select *
    into v_delivery
    from public.qb_order_delivery_movements movement
   where movement.preparation_item_id = new.preparation_item_id
   order by movement.confirmation_version desc nulls last, movement.delivered_at desc, movement.id desc
   limit 1;$select$;
begin
  if position(v_new_count in v_def) = 0 then
    if position(v_old_count in v_def) = 0 then raise exception 'No se encontró la guardia de movimientos para snapshot FIFO.'; end if;
    v_def := replace(v_def, v_old_count, v_new_count);
  end if;
  if position(v_new_select in v_def) = 0 then
    if position(v_old_select in v_def) = 0 then raise exception 'No se encontró la selección de movimiento para snapshot FIFO.'; end if;
    v_def := replace(v_def, v_old_select, v_new_select);
  end if;
  execute v_def;
end;
$$;

-- Explain the deferred-weight confirmation guard to the operator instead of
-- collapsing it into the generic missing-check message.
do $$
declare
  v_sig regprocedure := 'public.confirm_qb_matrix_delivery_finalization_v1(uuid,timestamptz,text)'::regprocedure;
  v_def text := pg_get_functiondef(v_sig);
  v_marker text := '  if exists (' || E'\n' ||
    '    select 1 from public.qb_order_items oi left join public.qb_order_delivery_items di on di.order_item_id=oi.id';
  v_insert text := E'  if exists (\n' ||
    '    select 1 from public.qb_order_items oi' || E'\n' ||
    '    left join public.qb_order_delivery_items di on di.order_item_id=oi.id' || E'\n' ||
    '    where oi.order_id=p_order_id and oi.physical_measurement_required' || E'\n' ||
    '      and (di.id is null or di.actual_weight_kg is null or di.actual_weight_kg<=0)' || E'\n' ||
    '  ) then raise exception ''Registra un peso físico válido antes de confirmar la entrega.''; end if;' || E'\n' ||
    v_marker;
  v_present text := 'Registra un peso físico válido antes de confirmar la entrega.';
begin
  if position(v_present in v_def) = 0 then
    if position(v_marker in v_def) = 0 then raise exception 'No se encontró la validación de líneas de Entrega.'; end if;
    v_def := replace(v_def, v_marker, v_insert);
    execute v_def;
  end if;
end;
$$;

commit;
