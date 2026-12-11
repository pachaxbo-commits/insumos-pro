begin;

alter table public.qb_receipt_lines add column if not exists commercial_tariff_unit_snapshot text;

create table if not exists public.qb_product_presentation_tariffs (
  presentation_id uuid primary key references public.qb_product_presentations(id) on delete cascade,
  amount numeric(14,4) not null check (amount > 0 and amount < 10000000000)
);
alter table public.qb_product_presentation_tariffs enable row level security;
revoke all on public.qb_product_presentation_tariffs from public, anon, authenticated;
grant select, insert, update, delete on public.qb_product_presentation_tariffs to authenticated;
drop policy if exists qb_presentation_tariffs_admin on public.qb_product_presentation_tariffs;
create policy qb_presentation_tariffs_admin on public.qb_product_presentation_tariffs
  for all to authenticated using (public.current_user_role() in ('admin','administrador'))
  with check (public.current_user_role() in ('admin','administrador'));

create table if not exists private.qb_order_presentation_tariffs (
  order_item_id uuid primary key references public.qb_order_items(id) on delete cascade,
  amount numeric(14,4)
);
revoke all on private.qb_order_presentation_tariffs from public, anon, authenticated;

create or replace function private.capture_qb_order_presentation_tariff()
returns trigger language plpgsql security definer set search_path = pg_catalog as $$
declare
  v_amount numeric;
begin
  if tg_op = 'UPDATE' and old.product_presentation_id is not distinct from new.product_presentation_id then
    return new;
  end if;
  if new.product_presentation_id is null or new.order_input_mode <> 'quantity' then
    delete from private.qb_order_presentation_tariffs where order_item_id = new.id;
    return new;
  end if;
  -- An existing deferred line, corrected administratively, requires a separate
  -- explicit price decision. Capture current prices only on normal order writes.
  if tg_op = 'INSERT' or not coalesce(old.physical_measurement_required, false) then
    select amount into v_amount from public.qb_product_presentation_tariffs
    where presentation_id = new.product_presentation_id;
  end if;
  insert into private.qb_order_presentation_tariffs(order_item_id, amount)
  values (new.id, v_amount)
  on conflict (order_item_id) do update set amount = excluded.amount;
  return new;
end;
$$;
revoke all on function private.capture_qb_order_presentation_tariff() from public, anon, authenticated;
drop trigger if exists qb_capture_order_presentation_tariff on public.qb_order_items;
create trigger qb_capture_order_presentation_tariff
  after insert or update of product_presentation_id on public.qb_order_items
  for each row execute function private.capture_qb_order_presentation_tariff();

create or replace function private.apply_qb_receipt_presentation_tariff()
returns trigger language plpgsql security definer set search_path = pg_catalog as $$
declare
  v_amount numeric;
  v_quantity numeric;
  v_label text;
  v_factor numeric;
begin
  if new.order_input_mode <> 'quantity' then return new; end if;
  if tg_op = 'UPDATE' and old.commercial_tariff_unit_snapshot is null then return new; end if;
  select tariff.amount, delivery.delivered_quantity, item.source_label, item.conversion_factor_to_base
  into v_amount, v_quantity, v_label, v_factor
  from public.qb_order_preparation_items preparation
  join private.qb_order_presentation_tariffs tariff on tariff.order_item_id = preparation.order_item_id
  join public.qb_order_items item on item.id = tariff.order_item_id
  join public.qb_order_delivery_items delivery on delivery.order_item_id = item.id
  where preparation.id = new.preparation_item_id and item.product_id = new.product_id;
  if not found then return new; end if;

  new.commercial_quantity_snapshot := v_quantity;
  new.commercial_unit_label_snapshot := v_label;
  new.commercial_conversion_factor_snapshot := v_factor;
  new.sale_price_independent_snapshot := true;
  new.base_price_used := v_amount;
  new.commercial_tariff_unit_snapshot := v_label;
  new.final_unit_price := public.qb_compound_unit_price(v_amount,
    new.distance_factor_percent, new.exigency_factor_percent, new.weather_factor_percent,
    new.extraordinary_factor_percent);
  if v_amount is null then new.final_unit_price := null; end if;
  new.sale_total_precise := round(v_quantity * new.final_unit_price, 8);
  new.line_total := round(new.sale_total_precise, 2);
  new.profit_total_precise := round(new.sale_total_precise - new.cost_total_precise, 8);
  new.profit_unit_precise := round(new.profit_total_precise / nullif(new.delivered_base_quantity, 0), 8);
  return new;
end;
$$;
revoke all on function private.apply_qb_receipt_presentation_tariff() from public, anon, authenticated;
drop trigger if exists zzzzz_qb_receipt_presentation_tariff on public.qb_receipt_lines;
create trigger zzzzz_qb_receipt_presentation_tariff
  before insert or update on public.qb_receipt_lines
  for each row execute function private.apply_qb_receipt_presentation_tariff();

-- Only explicit approval can fill a missing order snapshot. Changing catalog
-- tariffs cannot rewrite an earlier commercial decision.
create or replace function public.resolve_qb_order_presentation_tariff(p_item_id uuid, p_amount numeric, p_reason text)
returns void language plpgsql security definer set search_path = pg_catalog as $$
declare
  v_order uuid;
  v_receipt uuid;
begin
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador'), false) then
    raise exception 'Se requiere acceso de administrador.' using errcode = '42501';
  end if;
  if coalesce(p_amount,0) not between 0.0001 and 9999999999.9999
    or p_amount <> round(p_amount,4) or coalesce(length(trim(p_reason)),0) not between 3 and 500 then
    raise exception 'Registra la tarifa comercial aprobada y su motivo.';
  end if;
  select o.id into strict v_order from public.qb_orders o
  join public.qb_order_items i on i.order_id = o.id where i.id = p_item_id
  for update of o;
  perform 1 from public.qb_receipts r
  where exists (select 1 from public.qb_receipt_lines l where l.order_id=v_order and l.receipt_id=r.id)
  order by r.id for update;
  if exists(select 1 from public.qb_receipt_lines l join public.qb_receipts r on r.id=l.receipt_id
    where l.order_id=v_order and r.status='emitido') then
    raise exception 'La tarifa de un pedido con recibo emitido ya está cerrada.';
  end if;
  update private.qb_order_presentation_tariffs set amount=p_amount where order_item_id=p_item_id and amount is null;
  if not found then raise exception 'La línea ya tiene una tarifa o no usa una presentación con precio pendiente.'; end if;
  insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
  values(auth.uid(),'resolve_qb_order_presentation_tariff','qb_order_item',p_item_id,
    jsonb_build_object('amount',p_amount,'reason',trim(p_reason)));
  for v_receipt in select distinct l.receipt_id
    from public.qb_receipt_lines l join public.qb_receipts r on r.id=l.receipt_id
    join public.qb_order_preparation_items p on p.id=l.preparation_item_id
    where p.order_item_id=p_item_id and r.status='borrador'
  loop
    perform public.recalculate_qb_receipt_totals(v_receipt);
  end loop;
end;
$$;
revoke all on function public.resolve_qb_order_presentation_tariff(uuid,numeric,text) from public, anon;
grant execute on function public.resolve_qb_order_presentation_tariff(uuid,numeric,text) to authenticated;

create or replace function public.resolve_qb_receipt_presentation_tariff(p_line_id uuid, p_amount numeric, p_reason text)
returns void language plpgsql security definer set search_path = pg_catalog as $$
declare
  v_item uuid;
begin
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador'), false) then
    raise exception 'Se requiere acceso de administrador.' using errcode = '42501';
  end if;
  select p.order_item_id into strict v_item from public.qb_receipt_lines l
  join public.qb_receipts r on r.id=l.receipt_id
  join public.qb_order_preparation_items p on p.id=l.preparation_item_id
  where l.id=p_line_id and l.commercial_tariff_unit_snapshot is not null and r.status='borrador';
  perform public.resolve_qb_order_presentation_tariff(v_item, p_amount, p_reason);
end;
$$;
revoke all on function public.resolve_qb_receipt_presentation_tariff(uuid,numeric,text) from public, anon;
grant execute on function public.resolve_qb_receipt_presentation_tariff(uuid,numeric,text) to authenticated;

commit;
