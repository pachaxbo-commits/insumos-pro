begin;

-- An undo is a compensating operation. Historical inventory movements,
-- consumptions and reconciliation allocations remain immutable.
create table if not exists public.qb_delivery_reopen_events (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.qb_orders(id) on delete restrict,
  confirmation_id uuid not null references public.qb_order_delivery_confirmations(id) on delete restrict,
  confirmation_version integer not null check (confirmation_version > 0),
  idempotency_key text not null unique check (length(trim(idempotency_key)) between 8 and 200),
  expected_updated_at timestamptz not null,
  reason text not null check (length(trim(reason)) between 3 and 500),
  actor_id uuid not null references public.profiles(id) on delete restrict,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  constraint qb_delivery_reopen_events_order_version_unique unique(order_id, confirmation_version)
);

create table if not exists public.qb_delivery_inventory_compensations (
  id uuid primary key default gen_random_uuid(),
  reopen_event_id uuid not null references public.qb_delivery_reopen_events(id) on delete restrict,
  source_kind text not null check (source_kind in ('warehouse_delivery','reconciliation')),
  delivery_movement_id uuid not null references public.qb_order_delivery_movements(id) on delete restrict,
  reconciliation_request_id uuid references public.qb_same_day_reconciliation_requests(id) on delete restrict,
  reconciliation_allocation_id uuid references public.qb_same_day_reconciliation_allocations(id) on delete restrict,
  original_inventory_movement_id uuid not null unique references public.inventory_movements(id) on delete restrict,
  compensation_inventory_movement_id uuid not null unique references public.inventory_movements(id) on delete restrict,
  product_id uuid not null references public.products(id) on delete restrict,
  quantity numeric(18,6) not null check (quantity > 0),
  created_at timestamptz not null default now(),
  constraint qb_delivery_inventory_compensations_source_check check (
    (source_kind = 'warehouse_delivery' and reconciliation_request_id is null and reconciliation_allocation_id is null)
    or
    (source_kind = 'reconciliation' and reconciliation_request_id is not null and reconciliation_allocation_id is not null)
  ),
  constraint qb_delivery_inventory_compensations_allocation_unique unique(reconciliation_allocation_id)
);

create table if not exists public.qb_delivery_reconciliation_cancellations (
  id uuid primary key default gen_random_uuid(),
  reopen_event_id uuid not null references public.qb_delivery_reopen_events(id) on delete restrict,
  request_id uuid not null unique references public.qb_same_day_reconciliation_requests(id) on delete restrict,
  pending_quantity numeric(18,6) not null check (pending_quantity > 0),
  reconciled_quantity numeric(18,6) not null check (reconciled_quantity >= 0 and reconciled_quantity <= pending_quantity),
  cancelled_quantity numeric(18,6) not null check (cancelled_quantity >= 0),
  reason text not null check (length(trim(reason)) between 3 and 500),
  actor_id uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  constraint qb_delivery_reconciliation_cancellation_balance_check
    check (cancelled_quantity = pending_quantity - reconciled_quantity)
);

alter table public.inventory_lots
  alter column source_receipt_movement_id drop not null;
alter table public.inventory_lots
  add column if not exists source_delivery_compensation_id uuid
    references public.qb_delivery_inventory_compensations(id) on delete restrict,
  add column if not exists source_delivery_undo_consumption_id uuid
    references public.inventory_lot_consumptions(id) on delete restrict;
alter table public.inventory_lots
  drop constraint if exists inventory_lots_source_provenance_check;
alter table public.inventory_lots
  add constraint inventory_lots_source_provenance_check check (
    (source_receipt_movement_id is not null and source_delivery_compensation_id is null and source_delivery_undo_consumption_id is null)
    or
    (source_receipt_movement_id is null and source_delivery_compensation_id is not null)
  );
create unique index if not exists inventory_lots_delivery_undo_consumption_unique_idx
  on public.inventory_lots(source_delivery_undo_consumption_id)
  where source_delivery_undo_consumption_id is not null;
create unique index if not exists inventory_lots_delivery_undo_unknown_unique_idx
  on public.inventory_lots(source_delivery_compensation_id)
  where source_delivery_compensation_id is not null and source_delivery_undo_consumption_id is null;

-- Keep delivery snapshots for every confirmation cycle so an undo followed by
-- a reconfirmation creates new stock/FIFO movements instead of reusing old ones.
alter table public.qb_order_delivery_movements
  add column if not exists confirmation_version integer not null default 1;
update public.qb_order_delivery_movements dm
   set confirmation_version = coalesce(c.confirmation_version,1)
  from public.qb_order_delivery_confirmations c
 where c.order_id=dm.order_id;
alter table public.qb_order_delivery_movements
  drop constraint if exists qb_order_delivery_movements_item_unique;
drop index if exists public.qb_order_delivery_movements_delivery_item_unique_idx;
create unique index if not exists qb_order_delivery_movements_preparation_cycle_unique_idx
  on public.qb_order_delivery_movements(preparation_item_id, confirmation_version);
create unique index if not exists qb_order_delivery_movements_delivery_item_cycle_unique_idx
  on public.qb_order_delivery_movements(delivery_item_id, confirmation_version)
  where delivery_item_id is not null;
alter table public.qb_order_delivery_movements
  drop constraint if exists qb_order_delivery_movements_confirmation_version_check;
alter table public.qb_order_delivery_movements
  add constraint qb_order_delivery_movements_confirmation_version_check check (confirmation_version > 0);

alter table public.qb_same_day_reconciliation_requests
  add column if not exists cancelled_at timestamptz,
  add column if not exists cancelled_by uuid references public.profiles(id) on delete set null,
  add column if not exists cancellation_reason text;
alter table public.qb_same_day_reconciliation_requests
  drop constraint if exists qb_same_day_reconciliation_status_check,
  drop constraint if exists qb_same_day_reconciliation_pending_status_check,
  drop constraint if exists qb_same_day_reconciliation_cancellation_reason_check,
  add constraint qb_same_day_reconciliation_status_check
    check (status in ('pending', 'partial', 'reconciled', 'external_definitive', 'review', 'cancelled')),
  add constraint qb_same_day_reconciliation_cancellation_reason_check
    check (cancellation_reason is null or length(trim(cancellation_reason)) between 3 and 500),
  add constraint qb_same_day_reconciliation_pending_status_check check (
    (classification = 'pending' and pending_quantity > 0 and status in ('pending','partial','reconciled')
      and cancelled_at is null and cancelled_by is null and cancellation_reason is null)
    or
    (classification = 'pending' and pending_quantity > 0 and status = 'cancelled'
      and cancelled_at is not null and cancelled_by is not null and cancellation_reason is not null)
    or
    (classification = 'external_definitive' and pending_quantity = 0 and reconciled_quantity = 0 and status = 'external_definitive'
      and cancelled_at is null and cancelled_by is null and cancellation_reason is null)
    or
    (classification = 'review' and pending_quantity = 0 and reconciled_quantity = 0 and status = 'review'
      and cancelled_at is null and cancelled_by is null and cancellation_reason is null)
  );

alter table public.qb_delivery_reopen_events enable row level security;
alter table public.qb_delivery_inventory_compensations enable row level security;
alter table public.qb_delivery_reconciliation_cancellations enable row level security;
revoke all on public.qb_delivery_reopen_events,
  public.qb_delivery_inventory_compensations,
  public.qb_delivery_reconciliation_cancellations from public, anon, authenticated;
grant select on public.qb_delivery_reopen_events,
  public.qb_delivery_inventory_compensations,
  public.qb_delivery_reconciliation_cancellations to authenticated;
drop policy if exists "Operational roles can view delivery undo audit" on public.qb_delivery_reopen_events;
drop policy if exists "Operational roles can view delivery inventory compensations" on public.qb_delivery_inventory_compensations;
drop policy if exists "Operational roles view delivery request cancellations" on public.qb_delivery_reconciliation_cancellations;
create policy "Operational roles can view delivery undo audit"
  on public.qb_delivery_reopen_events for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_active
    and p.role in ('admin','administrador','inventario','entregador')));
create policy "Operational roles can view delivery inventory compensations"
  on public.qb_delivery_inventory_compensations for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_active
    and p.role in ('admin','administrador','inventario','entregador')));
create policy "Operational roles view delivery request cancellations"
  on public.qb_delivery_reconciliation_cancellations for select to authenticated
  using (exists (select 1 from public.profiles p where p.id = auth.uid() and p.is_active
    and p.role in ('admin','administrador','inventario','entregador')));

create or replace function private.compensate_qb_delivery_inventory_movement(
  p_reopen_event_id uuid,
  p_source_kind text,
  p_delivery_movement_id uuid,
  p_reconciliation_request_id uuid,
  p_reconciliation_allocation_id uuid,
  p_original_inventory_movement_id uuid,
  p_reason text,
  p_actor_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_original public.inventory_movements%rowtype;
  v_stock numeric(18,6);
  v_after numeric(18,6);
  v_compensation_id uuid;
  v_compensation_row_id uuid;
  v_consumption record;
  v_consumption_count integer;
  v_consumption_total numeric(18,6);
  v_has_fifo_run boolean;
begin
  select * into v_original from public.inventory_movements
   where id = p_original_inventory_movement_id for update;
  if v_original.id is null or v_original.movement_type <> 'salida' or v_original.quantity <= 0 then
    raise exception 'No se puede deshacer: un movimiento de salida relacionado no existe o no es válido.';
  end if;
  if p_source_kind='warehouse_delivery' and not exists (
    select 1 from public.qb_order_delivery_movements dm
     where dm.id=p_delivery_movement_id and dm.inventory_movement_id=v_original.id
       and dm.product_id=v_original.product_id and dm.warehouse_base_quantity=v_original.quantity
  ) then
    raise exception 'No se puede deshacer: el movimiento de almacén no coincide con la entrega registrada.';
  end if;
  if p_source_kind='reconciliation' and not exists (
    select 1 from public.qb_same_day_reconciliation_allocations a
      join public.qb_same_day_reconciliation_requests rr on rr.id=a.request_id
     where a.id=p_reconciliation_allocation_id and a.request_id=p_reconciliation_request_id
       and a.inventory_movement_id=v_original.id and a.quantity=v_original.quantity
       and rr.delivery_movement_id=p_delivery_movement_id and rr.product_id=v_original.product_id
  ) then
    raise exception 'No se puede deshacer: la asignación FIFO no coincide con la solicitud de conciliación.';
  end if;
  if exists (select 1 from public.qb_delivery_inventory_compensations c
      where c.original_inventory_movement_id = v_original.id) then
    raise exception 'Este movimiento de inventario ya fue compensado.';
  end if;
  select stock_current into v_stock from public.products
   where id = v_original.product_id and is_active and not coalesce(is_qb_loss_product,false) for update;
  if v_stock is null or v_stock < 0 then
    raise exception 'No se puede deshacer: el saldo actual del producto no es válido.';
  end if;
  v_after := v_stock + v_original.quantity;

  insert into public.inventory_movements(
    product_id,movement_type,quantity,stock_before,stock_after,reason,notes,created_by
  ) values (
    v_original.product_id,'entrada',v_original.quantity,v_stock,v_after,
    'Compensación auditada de entrega QB',
    left('Reversa ' || p_reopen_event_id::text || '; movimiento original ' || v_original.id::text ||
      '; motivo: ' || trim(p_reason),1000),p_actor_id
  ) returning id into v_compensation_id;
  update public.products set stock_current = v_after, updated_at = now()
   where id = v_original.product_id;

  insert into public.qb_delivery_inventory_compensations(
    reopen_event_id,source_kind,delivery_movement_id,reconciliation_request_id,
    reconciliation_allocation_id,original_inventory_movement_id,
    compensation_inventory_movement_id,product_id,quantity
  ) values (
    p_reopen_event_id,p_source_kind,p_delivery_movement_id,p_reconciliation_request_id,
    p_reconciliation_allocation_id,v_original.id,v_compensation_id,v_original.product_id,v_original.quantity
  ) returning id into v_compensation_row_id;

  select exists(select 1 from public.inventory_fifo_consumption_runs r
    where r.inventory_movement_id = v_original.id),
    count(*), coalesce(sum(c.quantity_consumed),0)
    into v_has_fifo_run,v_consumption_count,v_consumption_total
    from public.inventory_lot_consumptions c
   where c.inventory_movement_id = v_original.id;
  if v_consumption_total <> v_original.quantity then
    if v_consumption_count > 0 or v_has_fifo_run then
      raise exception 'No se puede deshacer: la trazabilidad FIFO de la salida % no coincide con su cantidad.', v_original.id;
    end if;
    -- Legacy movements without FIFO details return as an explicitly unvalued lot.
    insert into public.inventory_lots(
      product_id,source_receipt_movement_id,source_delivery_compensation_id,
      source_delivery_undo_consumption_id,initial_quantity,remaining_quantity,unit_cost,received_at
    ) values (
      v_original.product_id,null,v_compensation_row_id,null,v_original.quantity,
      v_original.quantity,null,now()
    );
  else
    for v_consumption in
      select c.id,c.quantity_consumed,c.unit_cost,c.product_id
        from public.inventory_lot_consumptions c
       where c.inventory_movement_id = v_original.id
       order by c.created_at,c.id for update
    loop
      if v_consumption.product_id <> v_original.product_id then
        raise exception 'No se puede deshacer: una asignación FIFO apunta a otro producto.';
      end if;
      insert into public.inventory_lots(
        product_id,source_receipt_movement_id,source_delivery_compensation_id,
        source_delivery_undo_consumption_id,initial_quantity,remaining_quantity,unit_cost,received_at
      ) values (
        v_original.product_id,null,v_compensation_row_id,v_consumption.id,
        v_consumption.quantity_consumed,v_consumption.quantity_consumed,v_consumption.unit_cost,now()
      );
    end loop;
  end if;
  return v_compensation_id;
end;
$$;

revoke all on function private.compensate_qb_delivery_inventory_movement(uuid,text,uuid,uuid,uuid,uuid,text,uuid)
  from public, anon, authenticated;

-- Cancelled requests stay visible in the ledger but cannot consume a later purchase.
create or replace function private.reconcile_qb_same_day_pending_for_product(
  p_product_id uuid,
  p_operational_date date,
  p_receipt_id uuid default null,
  p_actor_id uuid default null
)
returns numeric
language plpgsql
security definer
set search_path = pg_catalog
as $$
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
           lot.id as lot_id,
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
    v_available := v_source.available;
    while v_available > 0 and v_stock > 0 loop
      select request.* into v_request
        from public.qb_same_day_reconciliation_requests request
        join public.qb_order_delivery_movements delivery on delivery.id = request.delivery_movement_id
       where request.product_id = p_product_id
         and request.operational_date <= p_operational_date
         and request.classification = 'pending'
         and request.cancelled_at is null
         and request.status <> 'cancelled'
         and request.pending_quantity - request.reconciled_quantity >= 0.001
       order by delivery.delivered_at,delivery.id,request.id
       limit 1 for update of request;
      exit when not found;
      v_amount := trunc(least(v_available,v_stock,v_request.pending_quantity-v_request.reconciled_quantity),3);
      exit when v_amount <= 0;
      v_after := v_stock-v_amount;
      insert into public.inventory_movements(product_id,movement_type,quantity,stock_before,stock_after,reason,notes,created_by)
      values(p_product_id,'salida',v_amount,v_stock,v_after,'Conciliación de entrega QB',
        'Conciliación '||v_request.id::text||', pedido '||v_request.order_id::text||', ingreso '||v_source.source_id::text,p_actor_id)
      returning id into v_inventory_movement_id;
      update public.products set stock_current=v_after where id=p_product_id;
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
$$;

-- A direct status change cannot bypass the audited compensation RPC.
create or replace function private.prevent_reopen_with_pending_same_day_reconciliation()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
begin
  if old.status = 'confirmado' and new.status = 'reabierto' then
    if exists (select 1 from public.qb_receipt_orders ro join public.qb_receipts r on r.id=ro.receipt_id
      where ro.order_id=old.order_id and r.status='emitido') then
      raise exception 'La entrega tiene un recibo emitido; requiere anulación o rectificación autorizada antes de deshacerla.';
    end if;
    if not exists (select 1 from public.qb_delivery_reopen_events e
      where e.confirmation_id=old.id and e.confirmation_version=old.confirmation_version
        and e.reason is not null and length(trim(e.reason))>=3) then
      raise exception 'La entrega solo puede reabrirse mediante la operación auditada de compensación.';
    end if;
    if exists (
      select 1 from public.qb_order_delivery_movements dm
      where dm.order_id=old.order_id and dm.confirmation_version=old.confirmation_version
        and dm.warehouse_base_quantity>0
        and not exists (select 1 from public.inventory_movements im
          join public.qb_delivery_inventory_compensations c on c.original_inventory_movement_id=im.id
          where im.id=dm.inventory_movement_id and im.movement_type='salida'
            and im.quantity=dm.warehouse_base_quantity)
    ) then
      raise exception 'No se puede reabrir: falta compensar una salida de almacén.';
    end if;
    if exists (
      select 1 from public.qb_order_delivery_movements dm
      join public.qb_same_day_reconciliation_requests rr on rr.delivery_movement_id=dm.id
      join public.qb_same_day_reconciliation_allocations a on a.request_id=rr.id
      where dm.order_id=old.order_id and dm.confirmation_version=old.confirmation_version
        and not exists (select 1 from public.inventory_movements im
          join public.qb_delivery_inventory_compensations c on c.original_inventory_movement_id=im.id
          where im.id=a.inventory_movement_id and im.movement_type='salida' and im.quantity=a.quantity)
    ) then
      raise exception 'No se puede reabrir: falta revertir una asignación FIFO de conciliación.';
    end if;
    if exists (
      select 1 from public.qb_order_delivery_movements dm
      join public.qb_same_day_reconciliation_requests rr on rr.delivery_movement_id=dm.id
      where dm.order_id=old.order_id and dm.confirmation_version=old.confirmation_version
        and rr.classification='pending' and rr.cancelled_at is null
    ) then
      raise exception 'No se puede reabrir: primero debe cancelarse con auditoría la conciliación pendiente.';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function private.prevent_reopen_with_pending_same_day_reconciliation() from public, anon, authenticated;

create or replace function public.reopen_qb_matrix_delivery(
  p_order_id uuid,
  p_expected_updated_at timestamptz,
  p_reason text,
  p_idempotency_key text
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_order public.qb_orders%rowtype;
  v_confirmation public.qb_order_delivery_confirmations%rowtype;
  v_prior_event public.qb_delivery_reopen_events%rowtype;
  v_event public.qb_delivery_reopen_events%rowtype;
  v_delivery record;
  v_request public.qb_same_day_reconciliation_requests%rowtype;
  v_allocation record;
  v_receipt_id uuid;
  v_receipt_ids uuid[];
  v_period_start date;
  v_period_end date;
begin
  select role into v_role from public.profiles where id=v_user_id and is_active;
  if v_user_id is null or v_role not in ('admin','administrador','entregador') then
    raise exception 'Tu rol no puede deshacer entregas.' using errcode='42501';
  end if;
  if p_order_id is null or p_expected_updated_at is null
    or length(trim(coalesce(p_reason,''))) not between 3 and 500
    or length(trim(coalesce(p_idempotency_key,''))) not between 8 and 200 then
    raise exception 'Indica un motivo de 3 a 500 caracteres y una clave válida para deshacer la entrega.' using errcode='22023';
  end if;

  select * into v_prior_event from public.qb_delivery_reopen_events
   where idempotency_key=trim(p_idempotency_key);
  if found then
    if v_prior_event.actor_id<>v_user_id or v_prior_event.order_id<>p_order_id
      or v_prior_event.expected_updated_at<>p_expected_updated_at
      or v_prior_event.reason<>trim(p_reason) then
      raise exception 'La clave de deshacer ya fue utilizada para otra operación.' using errcode='23505';
    end if;
    return p_order_id;
  end if;

  select * into v_order from public.qb_orders where id=p_order_id for update;
  if v_order.id is null then raise exception 'No se encontró el pedido de la entrega.'; end if;
  -- Re-check after acquiring the order lock: two identical clicks can both
  -- miss the first lookup, then serialize here. The second must replay safely.
  select * into v_prior_event from public.qb_delivery_reopen_events
   where idempotency_key=trim(p_idempotency_key);
  if found then
    if v_prior_event.actor_id<>v_user_id or v_prior_event.order_id<>p_order_id
      or v_prior_event.expected_updated_at<>p_expected_updated_at
      or v_prior_event.reason<>trim(p_reason) then
      raise exception 'La clave de deshacer ya fue utilizada para otra operación.' using errcode='23505';
    end if;
    return p_order_id;
  end if;
  if v_order.updated_at is distinct from p_expected_updated_at then
    raise exception 'El pedido cambió después de abrir la Tabla. Actualízala antes de deshacer la entrega.' using errcode='40001';
  end if;
  select * into v_confirmation from public.qb_order_delivery_confirmations
   where order_id=p_order_id for update;
  if v_confirmation.id is null then raise exception 'No se encontró la confirmación de entrega.'; end if;
  if v_confirmation.status='reabierto' then
    if exists (select 1 from public.qb_delivery_reopen_events e
       where e.confirmation_id=v_confirmation.id and e.confirmation_version=v_confirmation.confirmation_version) then
      return p_order_id;
    end if;
    raise exception 'La entrega ya está deshecha; actualiza la Tabla antes de continuar.';
  end if;
  if v_confirmation.status<>'confirmado' or not (
    v_order.status in ('entregado_pendiente_recibo','recibo_emitido')
    or (v_order.status='incluido_en_recibo_borrador' and exists (
      select 1 from public.qb_receipt_orders ro join public.qb_receipts r on r.id=ro.receipt_id
       where ro.order_id=p_order_id and r.status='borrador' and ro.inclusion_status='borrador'
    ))
  ) then
    raise exception 'Solo se puede deshacer una entrega confirmada.';
  end if;
  if exists (select 1 from public.qb_receipt_orders ro join public.qb_receipts r on r.id=ro.receipt_id
      where ro.order_id=p_order_id and r.status='emitido') then
    raise exception 'Este pedido tiene un recibo emitido. Anúlalo o rectifícalo mediante el procedimiento autorizado antes de deshacer la entrega.';
  end if;

  -- Product locks follow the same product-first order as purchase reconciliation.
  perform p.id from public.products p
   where p.id in (
     select dm.product_id from public.qb_order_delivery_movements dm
      where dm.order_id=p_order_id and dm.confirmation_version=v_confirmation.confirmation_version
     union
     select rr.product_id from public.qb_order_delivery_movements dm
      join public.qb_same_day_reconciliation_requests rr on rr.delivery_movement_id=dm.id
      where dm.order_id=p_order_id and dm.confirmation_version=v_confirmation.confirmation_version
   ) order by p.id for update;
  perform rr.id from public.qb_same_day_reconciliation_requests rr
    join public.qb_order_delivery_movements dm on dm.id=rr.delivery_movement_id
   where dm.order_id=p_order_id and dm.confirmation_version=v_confirmation.confirmation_version
   order by rr.id for update of rr;

  insert into public.qb_delivery_reopen_events(
    order_id,confirmation_id,confirmation_version,idempotency_key,expected_updated_at,reason,actor_id
  ) values (
    p_order_id,v_confirmation.id,v_confirmation.confirmation_version,trim(p_idempotency_key),
    p_expected_updated_at,trim(p_reason),v_user_id
  ) returning * into v_event;

  for v_delivery in
    select dm.id,dm.product_id,dm.inventory_movement_id,dm.warehouse_base_quantity
      from public.qb_order_delivery_movements dm
     where dm.order_id=p_order_id and dm.confirmation_version=v_confirmation.confirmation_version
       and dm.warehouse_base_quantity>0
     order by dm.product_id,dm.id
  loop
    if v_delivery.inventory_movement_id is null then
      raise exception 'No se puede deshacer: la entrega registra stock de almacén pero no tiene movimiento vinculado.';
    end if;
    perform private.compensate_qb_delivery_inventory_movement(
      v_event.id,'warehouse_delivery',v_delivery.id,null,null,v_delivery.inventory_movement_id,
      trim(p_reason),v_user_id
    );
  end loop;

  for v_allocation in
    select a.id as allocation_id,a.request_id,a.inventory_movement_id,a.quantity,
           rr.delivery_movement_id,rr.product_id,dm.id as delivery_id
      from public.qb_order_delivery_movements dm
      join public.qb_same_day_reconciliation_requests rr on rr.delivery_movement_id=dm.id
      join public.qb_same_day_reconciliation_allocations a on a.request_id=rr.id
     where dm.order_id=p_order_id and dm.confirmation_version=v_confirmation.confirmation_version
     order by rr.product_id,a.id
  loop
    perform private.compensate_qb_delivery_inventory_movement(
      v_event.id,'reconciliation',v_allocation.delivery_id,v_allocation.request_id,
      v_allocation.allocation_id,v_allocation.inventory_movement_id,trim(p_reason),v_user_id
    );
  end loop;

  for v_request in
    select rr.* from public.qb_same_day_reconciliation_requests rr
      join public.qb_order_delivery_movements dm on dm.id=rr.delivery_movement_id
     where dm.order_id=p_order_id and dm.confirmation_version=v_confirmation.confirmation_version
       and rr.classification='pending' and rr.cancelled_at is null
     order by rr.id for update of rr
  loop
    insert into public.qb_delivery_reconciliation_cancellations(
      reopen_event_id,request_id,pending_quantity,reconciled_quantity,cancelled_quantity,reason,actor_id
    ) values (
      v_event.id,v_request.id,v_request.pending_quantity,v_request.reconciled_quantity,
      v_request.pending_quantity-v_request.reconciled_quantity,trim(p_reason),v_user_id
    );
    update public.qb_same_day_reconciliation_requests
       set status='cancelled',cancelled_at=now(),cancelled_by=v_user_id,
           cancellation_reason=trim(p_reason),updated_at=now()
     where id=v_request.id;
  end loop;

  select array_agg(distinct ro.receipt_id) into v_receipt_ids
    from public.qb_receipt_orders ro join public.qb_receipts r on r.id=ro.receipt_id
   where ro.order_id=p_order_id and r.status='borrador';
  delete from public.qb_receipt_orders ro using public.qb_receipts r
   where ro.receipt_id=r.id and ro.order_id=p_order_id and r.status='borrador';
  foreach v_receipt_id in array coalesce(v_receipt_ids,array[]::uuid[]) loop
    if not exists (select 1 from public.qb_receipt_orders where receipt_id=v_receipt_id) then
      delete from public.qb_receipts where id=v_receipt_id and status='borrador';
    else
      select min(coalesce(o.delivered_at,o.submitted_at))::date,
             max(coalesce(o.delivered_at,o.submitted_at))::date
        into v_period_start,v_period_end
        from public.qb_receipt_orders ro join public.qb_orders o on o.id=ro.order_id
       where ro.receipt_id=v_receipt_id;
      update public.qb_receipts set period_start=v_period_start,period_end=v_period_end
       where id=v_receipt_id and status='borrador';
      perform public.recalculate_qb_receipt_totals(v_receipt_id);
    end if;
  end loop;

  update public.qb_order_delivery_confirmations
     set status='reabierto',reopened_by=v_user_id,reopened_at=now(),reopen_reason=trim(p_reason),
         idempotency_key=trim(p_idempotency_key)
   where id=v_confirmation.id and status='confirmado';
  if not found then raise exception 'La confirmación cambió durante la reversión; no se aplicó ningún cambio.'; end if;
  update public.qb_orders set status='preparado',delivered_by=null,delivered_at=null where id=p_order_id;

  update public.qb_delivery_reopen_events e set details=jsonb_build_object(
    'compensations',coalesce((select jsonb_agg(jsonb_build_object(
      'original_movement_id',c.original_inventory_movement_id,
      'compensation_movement_id',c.compensation_inventory_movement_id,
      'source_kind',c.source_kind,'quantity',c.quantity
    ) order by c.created_at,c.id) from public.qb_delivery_inventory_compensations c where c.reopen_event_id=e.id),'[]'::jsonb),
    'cancelled_requests',coalesce((select jsonb_agg(jsonb_build_object(
      'request_id',c.request_id,'pending_quantity',c.pending_quantity,
      'reconciled_quantity',c.reconciled_quantity,'cancelled_quantity',c.cancelled_quantity
    ) order by c.created_at,c.id) from public.qb_delivery_reconciliation_cancellations c where c.reopen_event_id=e.id),'[]'::jsonb),
    'draft_receipts_detached',coalesce(array_length(v_receipt_ids,1),0),
    'client_expected_updated_at',p_expected_updated_at,
    'server_updated_at',v_order.updated_at
  ) where e.id=v_event.id;
  insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
  values(v_user_id,'reopen_qb_matrix_delivery','qb_order',p_order_id,
    jsonb_build_object('reopen_event_id',v_event.id,'confirmation_version',v_confirmation.confirmation_version,
      'idempotency_key',trim(p_idempotency_key),'reason',trim(p_reason),'actor_role',v_role,
      'stock_restored',true,'draft_receipts_detached',coalesce(array_length(v_receipt_ids,1),0),
      'client_expected_updated_at',p_expected_updated_at,'server_updated_at',v_order.updated_at));
  return p_order_id;
end;
$$;

revoke all on function public.reopen_qb_matrix_delivery(uuid,timestamptz,text,text) from public,anon;
grant execute on function public.reopen_qb_matrix_delivery(uuid,timestamptz,text,text) to authenticated;

-- The current confirmation cycle is immutable. A reconfirmation creates a new
-- delivery movement (and therefore a fresh stock and FIFO debit).
create or replace function public.confirm_qb_matrix_delivery_finalization_v1(
  p_order_id uuid,
  p_expected_updated_at timestamptz,
  p_idempotency_key text
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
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
    select 1 from public.qb_order_items oi left join public.qb_order_delivery_items di on di.order_item_id=oi.id
     where oi.order_id=p_order_id and (di.id is null or not di.delivery_check or coalesce(oi.conversion_factor_to_base,0)<=0)
  ) then raise exception 'Revisa la cantidad real y marca cada producto antes de confirmar.'; end if;
  perform p.id from public.products p
   where p.id in (select product_id from public.qb_order_delivery_items where order_id=p_order_id)
   order by p.id for update;

  for v_line in
    select di.*,prep.preparation_id,oi.base_unit_symbol as requested_base_unit_symbol
      from public.qb_order_delivery_items di
      join public.qb_order_preparation_items prep on prep.id=di.preparation_item_id
      join public.qb_order_items oi on oi.id=di.order_item_id
     where di.order_id=p_order_id order by di.product_id,di.id
  loop
    if exists (select 1 from public.qb_order_delivery_movements dm
        where dm.preparation_item_id=v_line.preparation_item_id and dm.confirmation_version=v_delivery_version) then
      raise exception 'Ya existe un movimiento para este ciclo de entrega; actualiza la Tabla antes de confirmar.';
    end if;
    select stock_current into v_before from public.products
     where id=v_line.product_id and is_active and not coalesce(is_qb_loss_product,false);
    if v_before is null then raise exception 'Producto de entrega no disponible.'; end if;
    v_warehouse:=least(greatest(v_before,0),round(v_line.delivered_base_quantity,3));
    v_pending:=round(v_line.delivered_base_quantity,3)-v_warehouse;
    update public.qb_order_delivery_items set
      warehouse_used_base_quantity=v_warehouse,
      pending_incoming_base_quantity=v_pending,
      external_definitive_base_quantity=0,
      origin_review_base_quantity=0,
      externally_sourced_base_quantity=v_pending,
      externally_sourced_quantity=round(v_pending/v_line.conversion_factor_to_base,6),
      source_origin_confirmed=true
     where id=v_line.id;
    v_inventory_movement:=null;
    if v_warehouse>0 then
      v_after:=v_before-v_warehouse;
      insert into public.inventory_movements(product_id,movement_type,quantity,stock_before,stock_after,reason,notes,created_by)
      values(v_line.product_id,'salida',v_warehouse,v_before,v_after,'Entrega QB',
        'Componente confirmado desde almacén; pedido '||p_order_id::text||'; ciclo '||v_delivery_version::text,v_user)
      returning id into v_inventory_movement;
      update public.products set stock_current=v_after where id=v_line.product_id;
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
        v_line.delivered_base_quantity,v_warehouse,v_pending,v_pending,0,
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
$$;

-- Prevent stale UI submissions from changing a cancelled historical request.
do $$
declare
  v_definition text;
  v_needle text := '    if v_request.idempotency_key = p_idempotency_key then';
  v_replacement text := '    if v_request.cancelled_at is not null or v_request.status = ''cancelled'' then' || E'\n' ||
    '      raise exception ''Esta conciliación fue cancelada al deshacer la entrega; usa el ciclo de entrega vigente.'';' || E'\n' ||
    '    end if;' || E'\n' || v_needle;
  v_occurrences integer;
begin
  select pg_get_functiondef('public.classify_qb_same_day_delivery_source(uuid,text,numeric,text,text)'::regprocedure)
    into v_definition;
  if position('Esta conciliación fue cancelada al deshacer la entrega' in v_definition) > 0 then
    return;
  end if;
  v_occurrences := (length(v_definition)-length(replace(v_definition,v_needle,'')))/length(v_needle);
  if v_occurrences <> 1 then
    raise exception 'No se pudo instalar la protección de conciliaciones canceladas; se encontró % anclas.',v_occurrences;
  end if;
  execute replace(v_definition,v_needle,v_replacement);
end;
$$;

revoke all on function private.reconcile_qb_same_day_pending_for_product(uuid,date,uuid,uuid) from public,anon,authenticated;
revoke all on function public.confirm_qb_matrix_delivery_finalization_v1(uuid,timestamptz,text) from public,anon;
grant execute on function public.confirm_qb_matrix_delivery_finalization_v1(uuid,timestamptz,text) to authenticated;

-- A prior confirmation cycle remains immutable, but its audited reversal must
-- allow the operator to edit the reopened delivery before a new confirmation.
do $$
declare
  v_signature regprocedure := 'public.save_qb_matrix_delivery_origin_with_unit(uuid,integer,numeric,numeric,boolean,numeric,text,text,numeric,numeric,numeric,numeric,boolean,text)'::regprocedure;
  v_definition text := pg_get_functiondef(v_signature);
  v_needle text := 'if v_delivery.id is not null and exists (';
  v_replacement text := $replace$if v_delivery.id is not null and exists (select 1 from public.qb_order_delivery_confirmations c join public.qb_order_items oi on oi.order_id=c.order_id where oi.id=p_order_item_id and c.status='confirmado') and exists ($replace$;
  v_occurrences integer;
begin
  select length(v_definition)-length(replace(v_definition,v_needle,'')) into v_occurrences;
  if v_occurrences=0 and strpos(v_definition,'c.status=''confirmado''')>0 then return; end if;
  if v_occurrences<>length(v_needle) then
    raise exception 'No se pudo habilitar la edición de entrega reabierta: ancla inesperada.';
  end if;
  execute replace(v_definition,v_needle,v_replacement);
end;
$$;

commit;
