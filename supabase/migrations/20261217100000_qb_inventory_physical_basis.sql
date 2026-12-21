begin;
-- No backfill: NULL continues to mean the original, unchanged inventory basis.
alter table public.qb_merchandise_receipt_lines add column if not exists physical_inventory_unit_id uuid references public.qb_units(id);
alter table public.qb_product_allowed_units add column if not exists physical_inventory_unit_id uuid references public.qb_units(id);
alter table public.qb_order_items add column if not exists physical_inventory_unit_id uuid references public.qb_units(id);
alter table public.inventory_movements add column if not exists physical_inventory_unit_id uuid references public.qb_units(id);
alter table public.inventory_lots add column if not exists physical_inventory_unit_id uuid references public.qb_units(id);
alter table public.inventory_lot_consumptions add column if not exists physical_inventory_unit_id uuid references public.qb_units(id);
drop index if exists public.qb_product_allowed_units_unit_unique_idx;
create unique index qb_product_allowed_units_unit_unique_idx on public.qb_product_allowed_units(product_id,usage_context,unit_id,coalesce(physical_inventory_unit_id,'00000000-0000-0000-0000-000000000000'::uuid)) where unit_id is not null;
-- Widen representation only. Existing numeric values are not recalculated.
alter table public.inventory_movements alter column quantity type numeric(18,6),alter column stock_before type numeric(18,6),alter column stock_after type numeric(18,6);
alter table public.inventory_lots alter column unit_cost type numeric(20,8);
alter table public.inventory_lot_consumptions alter column unit_cost type numeric(20,8),alter column total_cost type numeric(20,8);
create index if not exists inventory_lots_physical_fifo_idx on public.inventory_lots(product_id,physical_inventory_unit_id,received_at,created_at,id) where remaining_quantity>0;

create or replace function private.qb_physical_inventory_base(p_unit uuid)
returns uuid language sql stable security definer set search_path=pg_catalog as $$
 select base.id from public.qb_units u join public.qb_unit_dimensions d on d.id=u.dimension_id
 join public.qb_units base on base.dimension_id=d.id and base.code=case d.code when 'peso' then 'kg' when 'unidad' then 'unidad' when 'volumen' then 'litro' end
 where u.id=p_unit and u.is_active and d.is_active and base.is_active and u.conversion_factor_to_base>0
 and (d.code='peso' or u.code in ('unidad','litro'));
$$;
revoke all on function private.qb_physical_inventory_base(uuid) from public,anon,authenticated;

create or replace function private.qb_physical_stock(p_product uuid,p_unit uuid)
returns numeric language sql stable security definer set search_path=pg_catalog as $$
 select coalesce(sum(remaining_quantity),0) from public.inventory_lots where product_id=p_product and physical_inventory_unit_id=p_unit;
$$;
revoke all on function private.qb_physical_stock(uuid,uuid) from public,anon,authenticated;

create or replace function public.get_qb_physical_inventory_balances(p_products uuid[])
returns table(product_id uuid,unit_id uuid,unit_symbol text,quantity numeric,basis text)
language plpgsql stable security definer set search_path=pg_catalog as $$
begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','inventario','supervisor'),false) then raise exception 'No tienes permiso para consultar inventario.' using errcode='42501';end if;
 if cardinality(p_products)>1000 then raise exception 'Demasiados productos.';end if;
 return query select p.id,u.id,u.symbol,p.stock_current::numeric,'original'::text from public.products p
 join public.qb_product_unit_settings s on s.product_id=p.id join public.qb_units u on u.id=coalesce(s.base_inventory_unit_id,s.inventory_unit_id,s.base_unit_id)
 where p.id=any(p_products)
 union all
 select l.product_id,l.physical_inventory_unit_id,u.symbol,sum(l.remaining_quantity),'physical_lots'::text
 from public.inventory_lots l join public.qb_units u on u.id=l.physical_inventory_unit_id
 where l.product_id=any(p_products) and l.physical_inventory_unit_id is not null group by l.product_id,l.physical_inventory_unit_id,u.symbol;
end $$;
revoke all on function public.get_qb_physical_inventory_balances(uuid[]) from public,anon;
grant execute on function public.get_qb_physical_inventory_balances(uuid[]) to authenticated;

create or replace function private.remember_qb_physical_order_unit(p_product uuid,p_label text,p_base uuid)
returns uuid language plpgsql security definer set search_path=pg_catalog as $$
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
 select u.id into source from public.qb_units u where u.id=p_base and upper(u.symbol)=label;
 if source is null then
  -- Only mass has the existing per-operation deferred-measurement contract.
  if not exists(select 1 from public.qb_units u join public.qb_unit_dimensions d on d.id=u.dimension_id where u.id=p_base and d.code='peso') then return null;end if;
  insert into public.qb_unit_dimensions(code,name,base_unit_code) values('comercial','Etiquetas comerciales sin equivalencia física','etiqueta') on conflict(code) do nothing;
  select id into dimension from public.qb_unit_dimensions where code='comercial';
  insert into public.qb_units(dimension_id,code,name,symbol,conversion_factor_to_base,is_base,is_active)
   values(dimension,'commercial_'||md5(label),label,label,1,false,true) on conflict do nothing;
  select id into source from public.qb_units where code='commercial_'||md5(label);
 end if;
 insert into public.qb_product_allowed_units(product_id,usage_context,unit_id,physical_inventory_unit_id,is_active,is_default,min_quantity,quantity_step)
 values(p_product,'pedido',source,p_base,true,false,0.001,0.001) returning id into option;
 insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata) values(auth.uid(),'remember_qb_physical_order_unit','product',p_product,jsonb_build_object('label',label,'allowed_unit_id',option,'physical_inventory_unit_id',p_base,'fixed_equivalence',false));
 return option;
end $$;
revoke all on function private.remember_qb_physical_order_unit(uuid,text,uuid) from public,anon,authenticated;

create or replace function public.save_qb_physical_warehouse_purchase(p_line_id uuid,p_expected_updated_at timestamptz,p_purchase jsonb,p_quantity numeric,p_unit_id uuid)
returns uuid language plpgsql security definer set search_path=pg_catalog as $$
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
end $$;
revoke all on function public.save_qb_physical_warehouse_purchase(uuid,timestamptz,jsonb,numeric,uuid) from public,anon;
grant execute on function public.save_qb_physical_warehouse_purchase(uuid,timestamptz,jsonb,numeric,uuid) to authenticated;

create or replace function private.confirm_qb_physical_purchase(p_receipt uuid)
returns uuid language plpgsql security definer set search_path=pg_catalog as $$
declare line public.qb_merchandise_receipt_lines%rowtype; receipt public.qb_merchandise_receipts%rowtype; before_qty numeric; movement uuid; actor uuid:=auth.uid();
begin
 if actor is null or not coalesce(public.current_user_role() in ('admin','administrador','inventario','supervisor'),false) then raise exception 'No tienes permiso para confirmar compras.' using errcode='42501';end if;
 select * into receipt from public.qb_merchandise_receipts where id=p_receipt for update;
 if receipt.status='confirmado' then
  if not exists(select 1 from public.qb_merchandise_receipt_lines l join public.qb_merchandise_receipt_movements rm on rm.line_id=l.id join public.inventory_movements im on im.id=rm.inventory_movement_id join public.inventory_lots lot on lot.source_receipt_movement_id=rm.id where l.receipt_id=p_receipt and im.physical_inventory_unit_id=l.physical_inventory_unit_id and lot.physical_inventory_unit_id=l.physical_inventory_unit_id and im.quantity=l.base_quantity and lot.initial_quantity=l.base_quantity) then raise exception 'La compra confirmada tiene trazabilidad incompleta.';end if;
  return p_receipt;
 end if;
 if receipt.status is distinct from 'borrador' or (select count(*) from public.qb_merchandise_receipt_lines where receipt_id=p_receipt)<>1 then raise exception 'Compra física no válida.';end if;
 select * into strict line from public.qb_merchandise_receipt_lines where receipt_id=p_receipt for update;
 if line.physical_inventory_unit_id is null or line.base_unit_id<>line.physical_inventory_unit_id or not line.actual_base_quantity_recorded or line.base_quantity<=0 then raise exception 'Completa la cantidad física de la compra.';end if;
 perform 1 from public.products where id=line.product_id and is_active for update;
 if not found then raise exception 'Producto inactivo.';end if;
 perform pg_advisory_xact_lock(hashtextextended(line.product_id::text||':'||line.base_unit_id::text,0));
 before_qty:=private.qb_physical_stock(line.product_id,line.base_unit_id);
 insert into public.inventory_movements(product_id,movement_type,quantity,stock_before,stock_after,reason,notes,created_by,physical_inventory_unit_id)
 values(line.product_id,'entrada',line.base_quantity,before_qty,before_qty+line.base_quantity,'Compra física QB',line.notes,actor,line.base_unit_id) returning id into movement;
 update public.qb_merchandise_receipts set status='confirmado',confirmed_by=actor,confirmed_at=now(),updated_by=actor where id=p_receipt;
 insert into public.qb_merchandise_receipt_movements(receipt_id,line_id,product_id,inventory_movement_id,movement_type,movement_role,movement_quantity)
 values(p_receipt,line.id,line.product_id,movement,'entrada','direct_entry',line.base_quantity);
 insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata) values(actor,'confirm_qb_physical_purchase','qb_merchandise_receipt',p_receipt,jsonb_build_object('physical_inventory_unit_id',line.base_unit_id,'quantity',line.base_quantity,'inventory_movement_id',movement));
 return p_receipt;
end $$;
revoke all on function private.confirm_qb_physical_purchase(uuid) from public,anon,authenticated;

create or replace function public.get_qb_physical_purchase_inputs(p_lines uuid[])
returns table(line_id uuid,physical_inventory_unit_id uuid,actual_quantity numeric,actual_unit_id uuid)
language plpgsql stable security definer set search_path=pg_catalog as $$
begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','inventario','supervisor'),false) then raise exception 'No tienes permiso para consultar compras.' using errcode='42501';end if;
 return query select l.id,l.physical_inventory_unit_id,(s.snapshot->>'actual_quantity')::numeric,(s.snapshot->>'actual_unit_id')::uuid from public.qb_merchandise_receipt_lines l
 join public.qb_conversion_snapshots s on s.id=l.conversion_snapshot_id join public.qb_operational_warehouse_purchases visible on visible.id=l.id
 where l.id=any(p_lines) and s.snapshot->>'inventory_basis' in ('original','independent_physical_lots');
end $$;
revoke all on function public.get_qb_physical_purchase_inputs(uuid[]) from public,anon;
grant execute on function public.get_qb_physical_purchase_inputs(uuid[]) to authenticated;

create or replace function public.get_qb_physical_order_options()
returns table(product_id uuid,allowed_unit_id uuid,label text,physical_inventory_unit_id uuid,unit_symbol text)
language plpgsql stable security definer set search_path=pg_catalog as $$
begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','supervisor'),false) then raise exception 'No tienes permiso para crear pedidos.' using errcode='42501';end if;
 return query select a.product_id,a.id,u.symbol,a.physical_inventory_unit_id,b.symbol from public.qb_product_allowed_units a join public.qb_units u on u.id=a.unit_id join public.qb_units b on b.id=a.physical_inventory_unit_id
 join public.products p on p.id=a.product_id join public.qb_product_unit_settings s on s.product_id=p.id
 where a.usage_context='pedido' and a.is_active and u.is_active and b.is_active and p.is_active and p.is_sellable and s.is_qb_active and s.is_visible_in_qb_catalog;
end $$;
revoke all on function public.get_qb_physical_order_options() from public,anon;
grant execute on function public.get_qb_physical_order_options() to authenticated;

create or replace function private.capture_qb_order_physical_basis()
returns trigger language plpgsql security definer set search_path=pg_catalog as $$
declare basis uuid;
begin
 select physical_inventory_unit_id into basis from public.qb_product_allowed_units where id=new.allowed_unit_id and product_id=new.product_id and is_active;
 if basis is not null then
  if basis<>new.base_unit_id then raise exception 'La unidad física del pedido no coincide con su opción.';end if;
  new.physical_inventory_unit_id:=basis;
 elsif tg_op='UPDATE' and old.physical_inventory_unit_id is not null then raise exception 'La base física del pedido requiere una rectificación auditada.';
 end if;
 return new;
end $$;
revoke all on function private.capture_qb_order_physical_basis() from public,anon,authenticated;
drop trigger if exists capture_qb_order_physical_basis on public.qb_order_items;
create trigger capture_qb_order_physical_basis before insert or update of allowed_unit_id,base_unit_id on public.qb_order_items for each row execute function private.capture_qb_order_physical_basis();

create or replace function private.consume_qb_physical_fifo(p_delivery uuid)
returns void language plpgsql security definer set search_path=pg_catalog as $$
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
  values(lot.id,lot.product_id,p_delivery,movement.id,take,lot.unit_cost,round(take*lot.unit_cost,8),'known',movement.physical_inventory_unit_id);
  remaining:=remaining-take;
 end loop;
 if remaining>0 then raise exception 'Stock físico insuficiente; no se consumen lotes de otra unidad.';end if;
end $$;
revoke all on function private.consume_qb_physical_fifo(uuid) from public,anon,authenticated;

-- Complete deterministic definitions of the existing writers follow below.
CREATE OR REPLACE FUNCTION public.confirm_qb_warehouse_purchase_draft(p_receipt_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_user uuid := auth.uid();
  v_role text;
  v_receipt public.qb_merchandise_receipts%rowtype;
  v_lines integer;
  v_movements integer;
begin
  if v_user is null then raise exception 'Inicia sesión para confirmar el ingreso.'; end if;
  select role into v_role from public.profiles where id = v_user and is_active = true;
  if v_role is null or not coalesce(v_role in ('admin','administrador','inventario','supervisor'), false) then raise exception 'No tienes permisos para confirmar compras.'; end if;
  select * into v_receipt from public.qb_merchandise_receipts where id = p_receipt_id for update;
  if v_receipt.id is null then raise exception 'Compra no encontrada.'; end if;
  if exists(select 1 from public.qb_merchandise_receipt_lines where receipt_id=p_receipt_id and physical_inventory_unit_id is not null) then return private.confirm_qb_physical_purchase(p_receipt_id);end if;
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
  return p_receipt_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.create_inventory_lot_from_receipt_movement()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_product_id uuid;
  v_physical uuid;
  v_quantity numeric(18, 6);
  v_unit_cost numeric(20, 8);
  v_received_at timestamptz;
begin
  if new.movement_type <> 'entrada'
    or new.movement_role not in ('direct_entry', 'classified_output', 'purchase_rectification') then
    return new;
  end if;

  select
    new.product_id, line.physical_inventory_unit_id,
    least(new.movement_quantity, greatest(inventory.stock_after, 0)),
    case
      when new.classification_result_id is not null then
        case
          when result.assigned_cost is not null and result.assigned_cost > 0
            and result.base_quantity is not null and result.base_quantity > 0
            then round(result.assigned_cost / result.base_quantity, 8)
          else null
        end
      else
        case
          when line.total_cost is not null and (line.total_cost > 0 or line.physical_inventory_unit_id is not null and line.total_cost=0)
            and line.base_quantity is not null and line.base_quantity > 0
            then round(line.total_cost / line.base_quantity, 8)
          when line.reference_price is not null and line.reference_price > 0
            and ref_unit.id is not null and base_unit.id is not null
            and ref_dim.is_active and ref_dim.code = 'peso'
            and ref_unit.is_active and base_unit.is_active
            and ref_unit.dimension_id = base_unit.dimension_id
            and lower(coalesce(ref_unit.code, '')) <> 'cuartilla'
            and lower(coalesce(base_unit.code, '')) <> 'cuartilla'
            and ref_unit.conversion_factor_to_base > 0
            and base_unit.conversion_factor_to_base > 0
            then round(line.reference_price * base_unit.conversion_factor_to_base
              / ref_unit.conversion_factor_to_base, 8)
          else null
        end
    end,
    coalesce(receipt.confirmed_at, clock_timestamp())
    into v_product_id, v_physical, v_quantity, v_unit_cost, v_received_at
    from public.qb_merchandise_receipt_lines line
    join public.qb_merchandise_receipts receipt on receipt.id = line.receipt_id
    join public.inventory_movements inventory on inventory.id = new.inventory_movement_id
    left join public.qb_merchandise_receipt_classification_results result on result.id = new.classification_result_id
    left join public.qb_units ref_unit on ref_unit.id = line.reference_unit_id
    left join public.qb_unit_dimensions ref_dim on ref_dim.id = ref_unit.dimension_id
    left join public.qb_units base_unit on base_unit.id = line.base_unit_id
   where line.id = new.line_id
     and inventory.product_id = new.product_id;

  if v_product_id is null or v_quantity is null or v_quantity <= 0 then
    return new;
  end if;

  insert into public.inventory_lots (
    product_id, source_receipt_movement_id, initial_quantity, remaining_quantity, unit_cost, received_at, physical_inventory_unit_id
  ) values (
    v_product_id, new.id, v_quantity, v_quantity, v_unit_cost, coalesce(v_received_at, now()), v_physical
  ) on conflict (source_receipt_movement_id) do nothing;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.consume_inventory_fifo_for_delivery()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_remaining numeric(18, 6) := new.warehouse_base_quantity;
  v_take numeric(18, 6);
  v_stock_before numeric(18, 6);
  v_movement_quantity numeric(18, 6);
  v_lot_total numeric(18, 6);
  v_gap numeric(18, 6);
  v_lot record;
begin
  if exists(select 1 from public.inventory_movements where id=new.inventory_movement_id and physical_inventory_unit_id is not null) then perform private.consume_qb_physical_fifo(new.id);return new;end if;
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

  select coalesce(sum(remaining_quantity), 0) into v_lot_total
    from public.inventory_lots where physical_inventory_unit_id is null and product_id = new.product_id;
  v_take := least(v_remaining, greatest(v_stock_before - v_lot_total, 0));
  if v_take > 0 then
    insert into public.inventory_lot_consumptions (
      lot_id, product_id, delivery_movement_id, inventory_movement_id,
      quantity_consumed, unit_cost, total_cost, cost_status
    ) values (null, new.product_id, new.id, new.inventory_movement_id,
              v_take, null, null, 'historical_unknown');
    v_remaining := v_remaining - v_take;
  end if;

  for v_lot in
    select id, remaining_quantity, unit_cost
      from public.inventory_lots
     where physical_inventory_unit_id is null and product_id = new.product_id
       and remaining_quantity > 0
     order by received_at, created_at, id
     for update
  loop
    exit when v_remaining <= 0;
    v_take := least(v_remaining, v_lot.remaining_quantity);

    update public.inventory_lots
       set remaining_quantity = remaining_quantity - v_take
     where id = v_lot.id;

    insert into public.inventory_lot_consumptions (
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

  if v_remaining > 0 then
    insert into public.inventory_lot_consumptions (
      lot_id, product_id, delivery_movement_id, inventory_movement_id,
      quantity_consumed, unit_cost, total_cost, cost_status
    ) values (
      null, new.product_id, new.id, new.inventory_movement_id,
      v_remaining, null, null, 'historical_unknown'
    );
  end if;

  return new;
end;
$function$;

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

CREATE OR REPLACE FUNCTION private.insert_qb_internal_catalog_order(p_order_mode text, p_customer_account_id uuid, p_customer_location_id uuid, p_business_name text, p_full_name text, p_phone text, p_email text, p_address text, p_location_label text, p_location_reference text, p_customer_notes text, p_items jsonb, p_idempotency_key text)
 RETURNS TABLE(created_order_id uuid, order_reference text, result_code text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_user_role text;
  v_customer public.customer_accounts%rowtype;
  v_location public.qb_customer_locations%rowtype;
  v_existing public.qb_orders%rowtype;
  v_order_id uuid;
  v_reference text;
  v_customer_snapshot jsonb;
  v_location_snapshot jsonb;
  v_item jsonb;
  v_product record;
  v_allowed public.qb_product_allowed_units%rowtype;
  v_base_unit public.qb_units%rowtype;
  v_source_unit public.qb_units%rowtype;
  v_presentation public.qb_product_presentations%rowtype;
  v_comp record;
  v_quantity numeric(18, 6);
  v_base_quantity numeric(18, 6);
  v_factor numeric(18, 9);
  v_item_id uuid;
  v_snapshot_id uuid;
  v_sort_order integer := 0;
  v_seen_products uuid[] := '{}';
  v_product_id uuid;
  v_allowed_unit_id uuid;
  v_business_name text := trim(coalesce(p_business_name, ''));
  v_full_name text := trim(coalesce(p_full_name, ''));
  v_phone text := trim(coalesce(p_phone, ''));
  v_email text := nullif(lower(trim(coalesce(p_email, ''))), '');
  v_address text := trim(coalesce(p_address, ''));
  v_location_label text := nullif(trim(coalesce(p_location_label, '')), '');
  v_location_reference text := nullif(trim(coalesce(p_location_reference, '')), '');
begin
  created_order_id := null;
  order_reference := null;
  result_code := 'invalid_request';

  if v_user_id is null then
    result_code := 'unauthenticated';
    return next;
    return;
  end if;

  select profile.role
  into v_user_role
  from public.profiles profile
  where profile.id = v_user_id
    and profile.is_active = true;

  if v_user_role is null or v_user_role not in ('admin', 'administrador', 'supervisor') then
    result_code := 'forbidden';
    return next;
    return;
  end if;

  if p_order_mode not in ('registered', 'guest') then
    result_code := 'invalid_mode';
    return next;
    return;
  end if;

  if p_idempotency_key is null or p_idempotency_key !~ '^[0-9a-fA-F-]{32,64}$' then
    result_code := 'invalid_idempotency';
    return next;
    return;
  end if;

  perform pg_advisory_xact_lock(hashtextextended(
    'qb-internal-order:' || v_user_id::text || ':' || p_idempotency_key,
    0
  ));

  if p_order_mode = 'registered' then
    select *
    into v_customer
    from public.customer_accounts customer
    where customer.id = p_customer_account_id
      and customer.is_active = true;

    if not found then
      result_code := 'invalid_customer';
      return next;
      return;
    end if;

    select *
    into v_location
    from public.qb_customer_locations location
    where location.id = p_customer_location_id
      and location.customer_account_id = v_customer.id
      and location.is_active = true;

    if not found then
      result_code := 'invalid_location';
      return next;
      return;
    end if;

    select *
    into v_existing
    from public.qb_orders orders
    where orders.order_mode = 'registered'
      and orders.customer_account_id = v_customer.id
      and orders.idempotency_key = p_idempotency_key
    limit 1;

    v_customer_snapshot := jsonb_build_object(
      'business_name', v_customer.business_name,
      'full_name', v_customer.responsible_name,
      'email', v_customer.email,
      'phone', v_customer.phone
    );
    v_location_snapshot := jsonb_build_object(
      'label', v_location.label,
      'address', v_location.address,
      'reference', v_location.reference,
      'phone', v_location.phone,
      'latitude', v_location.latitude,
      'longitude', v_location.longitude,
      'google_place_id', v_location.google_place_id
    );
  else
    if p_customer_account_id is not null or p_customer_location_id is not null then
      result_code := 'invalid_identity';
      return next;
      return;
    end if;

    if length(v_business_name) not between 2 and 120
      or length(v_full_name) not between 2 and 120
      or length(v_phone) not between 7 and 25
      or regexp_replace(v_phone, '[^0-9]', '', 'g') !~ '^[0-9]{7,15}$'
      or length(v_address) not between 5 and 300
      or (v_email is not null and (
        length(v_email) > 254
        or v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
      ))
      or (v_location_label is not null and length(v_location_label) not between 2 and 80)
      or (v_location_reference is not null and length(v_location_reference) > 300)
    then
      result_code := 'invalid_contact';
      return next;
      return;
    end if;

    select *
    into v_existing
    from public.qb_orders orders
    where orders.order_mode = 'guest'
      and orders.idempotency_key = p_idempotency_key
    limit 1;

    v_customer_snapshot := jsonb_build_object(
      'business_name', v_business_name,
      'full_name', v_full_name,
      'phone', v_phone,
      'email', v_email
    );
    v_location_snapshot := jsonb_build_object(
      'label', v_location_label,
      'address', v_address,
      'reference', v_location_reference
    );
  end if;

  if found then
    created_order_id := v_existing.id;
    order_reference := v_existing.public_reference;
    result_code := 'already_created';
    return next;
    return;
  end if;

  if p_customer_notes is not null and length(trim(p_customer_notes)) > 1000 then
    result_code := 'invalid_notes';
    return next;
    return;
  end if;

  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    result_code := 'empty_cart';
    return next;
    return;
  end if;

  if jsonb_array_length(p_items) > 30 then
    result_code := 'too_many_items';
    return next;
    return;
  end if;

  -- First pass: validate all items and unit compatibilities before creating the order header
  for v_item in select * from jsonb_array_elements(p_items)
  loop
    if jsonb_typeof(v_item) <> 'object'
      or not coalesce((v_item ->> 'product_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$', false)
      or not coalesce((v_item ->> 'allowed_unit_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$', false)
      or not coalesce((v_item ->> 'quantity') ~ '^[0-9]+(\.[0-9]+)?$', false)
      or length(trim(coalesce(v_item ->> 'notes', ''))) > 500
    then
      result_code := 'invalid_items';
      return next;
      return;
    end if;

    v_product_id := (v_item ->> 'product_id')::uuid;
    v_allowed_unit_id := (v_item ->> 'allowed_unit_id')::uuid;
    v_quantity := (v_item ->> 'quantity')::numeric;

    if v_quantity <= 0 or v_quantity > 10000
      or abs(v_quantity * 1000 - round(v_quantity * 1000)) > 0.000001 then
      result_code := 'invalid_quantity';
      return next;
      return;
    end if;

    select
      product.id,
      coalesce((select d.code='peso' from public.qb_product_allowed_units a join public.qb_units u on u.id=a.physical_inventory_unit_id join public.qb_unit_dimensions d on d.id=u.dimension_id where a.id=v_allowed_unit_id and a.product_id=product.id and a.is_active),product.controls_actual_weight,false) as controls_actual_weight,
      coalesce((select a.physical_inventory_unit_id from public.qb_product_allowed_units a where a.id=v_allowed_unit_id and a.product_id=product.id and a.is_active),settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as base_unit_id
    into v_product
    from public.products product
    join public.qb_product_unit_settings settings on settings.product_id = product.id
    where product.id = v_product_id
      and product.is_active = true
      and coalesce(product.is_sellable, true) = true
      and coalesce(product.is_qb_loss_product, false) = false
      and settings.is_qb_active = true
      and settings.is_visible_in_qb_catalog = true;

    if not found then
      result_code := 'product_unavailable';
      return next;
      return;
    end if;

    if v_product.id = any(v_seen_products) then
      result_code := 'duplicate_product';
      return next;
      return;
    end if;
    v_seen_products := array_append(v_seen_products, v_product.id);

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
      )
    then
      result_code := 'invalid_unit';
      return next;
      return;
    end if;

    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      v_product.id,
      v_product.base_unit_id,
      v_product.controls_actual_weight,
      v_allowed.unit_id,
      v_allowed.presentation_id
    );

    if not coalesce(v_comp.is_valid, false) then
      result_code := 'invalid_unit';
      return next;
      return;
    end if;
  end loop;

  v_reference := 'QB-' || to_char(now(), 'YYYYMMDD') || '-' ||
    upper(substr(replace(extensions.gen_random_uuid()::text, '-', ''), 1, 6));

  insert into public.qb_orders (
    public_reference,
    customer_account_id,
    customer_location_id,
    order_mode,
    customer_notes,
    customer_snapshot,
    location_snapshot,
    idempotency_key
  ) values (
    v_reference,
    case when p_order_mode = 'registered' then v_customer.id else null end,
    case when p_order_mode = 'registered' then v_location.id else null end,
    p_order_mode,
    nullif(trim(coalesce(p_customer_notes, '')), ''),
    v_customer_snapshot,
    v_location_snapshot,
    p_idempotency_key
  ) returning id into v_order_id;

  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_sort_order := v_sort_order + 1;
    v_product_id := (v_item ->> 'product_id')::uuid;
    v_allowed_unit_id := (v_item ->> 'allowed_unit_id')::uuid;
    v_quantity := (v_item ->> 'quantity')::numeric;

    select
      product.id,
      coalesce((select d.code='peso' from public.qb_product_allowed_units a join public.qb_units u on u.id=a.physical_inventory_unit_id join public.qb_unit_dimensions d on d.id=u.dimension_id where a.id=v_allowed_unit_id and a.product_id=product.id and a.is_active),product.controls_actual_weight,false) as controls_actual_weight,
      coalesce((select a.physical_inventory_unit_id from public.qb_product_allowed_units a where a.id=v_allowed_unit_id and a.product_id=product.id and a.is_active),settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as base_unit_id
    into v_product
    from public.products product
    join public.qb_product_unit_settings settings on settings.product_id = product.id
    where product.id = v_product_id;

    select * into v_allowed
    from public.qb_product_allowed_units allowed
    where allowed.id = v_allowed_unit_id;

    select * into v_base_unit
    from public.qb_units unit
    where unit.id = v_product.base_unit_id and unit.is_active = true;

    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      v_product.id,
      v_base_unit.id,
      v_product.controls_actual_weight,
      v_allowed.unit_id,
      v_allowed.presentation_id
    );

    if not coalesce(v_comp.is_valid, false) then
      raise exception '%', coalesce(v_comp.error_message, 'La unidad comercial no tiene equivalencia física válida.');
    end if;

    if v_allowed.unit_id is not null then
      select * into v_source_unit
      from public.qb_units unit
      where unit.id = v_allowed.unit_id and unit.is_active = true;

      if v_comp.physical_measurement_required then
        insert into public.qb_order_items (
          order_id, product_id, allowed_unit_id, source_kind, source_unit_id,
          source_label, requested_quantity, base_unit_id, base_unit_symbol,
          base_quantity, conversion_factor_to_base, customer_notes, sort_order,
          physical_measurement_required
        ) values (
          v_order_id, v_product.id, v_allowed.id, 'universal_unit', v_source_unit.id,
          v_source_unit.symbol, v_quantity, v_base_unit.id, v_base_unit.symbol,
          null, null, nullif(trim(coalesce(v_item ->> 'notes', '')), ''), v_sort_order,
          true
        );
        continue;
      end if;

      v_factor := v_comp.conversion_factor;
      v_base_quantity := round(v_quantity * v_factor, 6);

      insert into public.qb_order_items (
        order_id, product_id, allowed_unit_id, source_kind, source_unit_id,
        source_label, requested_quantity, base_unit_id, base_unit_symbol,
        base_quantity, conversion_factor_to_base, customer_notes, sort_order,
        physical_measurement_required
      ) values (
        v_order_id, v_product.id, v_allowed.id, 'universal_unit', v_source_unit.id,
        v_source_unit.symbol, v_quantity, v_base_unit.id, v_base_unit.symbol,
        v_base_quantity, v_factor, nullif(trim(coalesce(v_item ->> 'notes', '')), ''), v_sort_order,
        false
      ) returning id into v_item_id;

      insert into public.qb_conversion_snapshots (
        source_table, source_id, product_id, dimension_code, source_kind,
        source_unit_id, source_label, source_quantity, base_unit_id,
        base_unit_symbol, base_quantity, conversion_factor_to_base, snapshot, created_by
      ) values (
        'qb_order_items', v_item_id, v_product.id, 'pedido', 'universal_unit',
        v_source_unit.id, v_source_unit.symbol, v_quantity, v_base_unit.id,
        v_base_unit.symbol, v_base_quantity, v_factor,
        jsonb_build_object('allowed_unit_id', v_allowed.id, 'unit_name', v_source_unit.name),
        v_user_id
      ) returning id into v_snapshot_id;
    else
      select * into v_presentation
      from public.qb_product_presentations presentation
      where presentation.id = v_allowed.presentation_id
        and presentation.product_id = v_product.id
        and presentation.is_active = true
        and presentation.allow_order = true;

      v_factor := v_comp.conversion_factor;
      v_base_quantity := round(v_quantity * v_factor, 6);

      insert into public.qb_order_items (
        order_id, product_id, allowed_unit_id, source_kind, product_presentation_id,
        source_label, requested_quantity, base_unit_id, base_unit_symbol,
        base_quantity, conversion_factor_to_base, customer_notes, sort_order,
        physical_measurement_required
      ) values (
        v_order_id, v_product.id, v_allowed.id, 'product_presentation', v_presentation.id,
        v_presentation.symbol, v_quantity, v_base_unit.id, v_base_unit.symbol,
        v_base_quantity, v_factor, nullif(trim(coalesce(v_item ->> 'notes', '')), ''), v_sort_order,
        false
      ) returning id into v_item_id;

      insert into public.qb_conversion_snapshots (
        source_table, source_id, product_id, dimension_code, source_kind,
        product_presentation_id, source_label, source_quantity, base_unit_id,
        base_unit_symbol, base_quantity, conversion_factor_to_base, snapshot, created_by
      ) values (
        'qb_order_items', v_item_id, v_product.id, 'pedido', 'product_presentation',
        v_presentation.id, v_presentation.symbol, v_quantity, v_base_unit.id,
        v_base_unit.symbol, v_base_quantity, v_factor,
        jsonb_build_object('allowed_unit_id', v_allowed.id, 'presentation_name', v_presentation.name),
        v_user_id
      ) returning id into v_snapshot_id;
    end if;

    update public.qb_order_items
    set conversion_snapshot_id = v_snapshot_id
    where id = v_item_id;
  end loop;

  created_order_id := v_order_id;
  order_reference := v_reference;
  result_code := 'created';
  return next;
end;
$function$;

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
    if exists (select 1 from public.qb_order_delivery_movements dm
        where dm.preparation_item_id=v_line.preparation_item_id and dm.confirmation_version=v_delivery_version) then
      raise exception 'Ya existe un movimiento para este ciclo de entrega; actualiza la Tabla antes de confirmar.';
    end if;
    select stock_current into v_before from public.products
     where id=v_line.product_id and is_active and not coalesce(is_qb_loss_product,false);
    if v_line.physical_inventory_unit_id is not null then perform pg_advisory_xact_lock(hashtextextended(v_line.product_id::text||':'||v_line.physical_inventory_unit_id::text,0));v_before:=private.qb_physical_stock(v_line.product_id,v_line.physical_inventory_unit_id);end if;
    if v_before is null then raise exception 'Producto de entrega no disponible.'; end if;
    v_warehouse:=least(greatest(v_before,0),round(v_line.delivered_base_quantity,case when v_line.physical_inventory_unit_id is null then 3 else 6 end));
    v_pending:=round(v_line.delivered_base_quantity,case when v_line.physical_inventory_unit_id is null then 3 else 6 end)-v_warehouse;
    if v_line.physical_inventory_unit_id is not null and v_pending>0 then raise exception 'Stock insuficiente en la unidad física seleccionada; no se utilizarán otras unidades.';end if;
    update public.qb_order_delivery_items set
      warehouse_used_base_quantity=v_warehouse,
      pending_incoming_base_quantity=v_pending,
      external_definitive_base_quantity=0,
      origin_review_base_quantity=0,
      externally_sourced_base_quantity=v_pending,
      externally_sourced_quantity=case when v_line.physical_measurement_required then 0 else round(v_pending/v_line.conversion_factor_to_base,6) end,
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
$function$;

CREATE OR REPLACE FUNCTION private.compensate_qb_delivery_inventory_movement(p_reopen_event_id uuid, p_source_kind text, p_delivery_movement_id uuid, p_reconciliation_request_id uuid, p_reconciliation_allocation_id uuid, p_original_inventory_movement_id uuid, p_reason text, p_actor_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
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
  if v_original.physical_inventory_unit_id is not null then perform pg_advisory_xact_lock(hashtextextended(v_original.product_id::text||':'||v_original.physical_inventory_unit_id::text,0));v_stock:=private.qb_physical_stock(v_original.product_id,v_original.physical_inventory_unit_id);end if;
  if v_stock is null or v_stock < 0 then
    raise exception 'No se puede deshacer: el saldo actual del producto no es válido.';
  end if;
  v_after := v_stock + v_original.quantity;

  insert into public.inventory_movements(
    product_id,movement_type,quantity,stock_before,stock_after,reason,notes,created_by,physical_inventory_unit_id
  ) values (
    v_original.product_id,'entrada',v_original.quantity,v_stock,v_after,
    'Compensación auditada de entrega QB',
    left('Reversa ' || p_reopen_event_id::text || '; movimiento original ' || v_original.id::text ||
      '; motivo: ' || trim(p_reason),1000),p_actor_id,v_original.physical_inventory_unit_id
  ) returning id into v_compensation_id;
  if v_original.physical_inventory_unit_id is null then update public.products set stock_current = v_after, updated_at = now() where id = v_original.product_id;end if;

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
      source_delivery_undo_consumption_id,initial_quantity,remaining_quantity,unit_cost,received_at,physical_inventory_unit_id
    ) values (
      v_original.product_id,null,v_compensation_row_id,null,v_original.quantity,
      v_original.quantity,null,now(),v_original.physical_inventory_unit_id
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
        source_delivery_undo_consumption_id,initial_quantity,remaining_quantity,unit_cost,received_at,physical_inventory_unit_id
      ) values (
        v_original.product_id,null,v_compensation_row_id,v_consumption.id,
        v_consumption.quantity_consumed,v_consumption.quantity_consumed,v_consumption.unit_cost,now(),v_original.physical_inventory_unit_id
      );
    end loop;
  end if;
  return v_compensation_id;
end;
$function$;
CREATE OR REPLACE FUNCTION public.enforce_qb_physical_order_unit()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_symbol text;
  v_base_unit_id uuid;
  v_controls_weight boolean;
  v_comp record;
begin
  if new.usage_context <> 'pedido' or not new.is_active then
    return new;
  end if;

  select coalesce(unit.symbol, presentation.symbol)
  into v_symbol
  from (select 1) seed
  left join public.qb_units unit on unit.id = new.unit_id
  left join public.qb_product_presentations presentation
    on presentation.id = new.presentation_id;

  if upper(replace(trim(coalesce(v_symbol, '')), '.', '')) in ('BS', 'BOB') then
    raise exception
      'QB_CURRENCY_IS_NOT_QUANTITY_UNIT: usa la modalidad por importe en Bs, no una unidad física BS.';
  end if;

  select
    coalesce(new.physical_inventory_unit_id,settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id),
    (coalesce(product.controls_actual_weight,false) or exists(select 1 from public.qb_units u join public.qb_unit_dimensions d on d.id=u.dimension_id where u.id=new.physical_inventory_unit_id and d.code='peso'))
  into v_base_unit_id, v_controls_weight
  from public.products product
  join public.qb_product_unit_settings settings on settings.product_id = product.id
  where product.id = new.product_id;

  if v_base_unit_id is not null then
    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      new.product_id,
      v_base_unit_id,
      v_controls_weight,
      new.unit_id,
      new.presentation_id
    );

    if not coalesce(v_comp.is_valid, false) then
      raise exception '%: %', coalesce(v_comp.error_code, 'QB_INCOMPATIBLE_ORDER_UNIT'),
        coalesce(v_comp.error_message, 'La unidad comercial no es compatible con la unidad física de inventario.');
    end if;
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.save_qb_matrix_delivery_item_with_weight_v2(p_order_item_id uuid, p_expected_version integer, p_externally_sourced_quantity numeric, p_delivered_quantity numeric, p_delivery_check boolean, p_actual_weight_kg numeric, p_note text, p_idempotency_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_preparation_item public.qb_order_preparation_items%rowtype;
  v_existing_delivery public.qb_order_delivery_items%rowtype;
  v_effective_weight numeric;
  v_base_unit_kg_factor numeric;
  v_physical_quantity numeric;
  v_result jsonb;
begin
  select preparation_item.*
  into v_preparation_item
  from public.qb_order_preparation_items preparation_item
  where preparation_item.order_item_id = p_order_item_id
  for update;

  if v_preparation_item.id is null
    or v_preparation_item.prepared_at_line is null
  then
    raise exception 'Inventario todavía no revisó esta línea.';
  end if;

  select * into v_existing_delivery
  from public.qb_order_delivery_items
  where order_item_id = p_order_item_id;

  -- Resolve canonical kg factor of the inventory base unit (works for both canonical 'peso'
  -- and legacy weight units like legacy_1 'KG', while returning NULL for 'UNIDAD' inventory
  -- so Case 3 discrete stock is NEVER converted from kg!).
  select private.qb_weight_unit_kg_factor(unit.code, unit.name, unit.symbol)
  into v_base_unit_kg_factor
  from public.qb_order_items item
  join public.products product on product.id = item.product_id and (product.controls_actual_weight or item.physical_measurement_required)
  join public.qb_units unit on unit.id = item.base_unit_id and unit.is_active
  where item.id = p_order_item_id;

  v_effective_weight := case
    when p_actual_weight_kg is not null then p_actual_weight_kg
    when v_existing_delivery.id is null and exists (
      select 1 from public.qb_order_items oi where oi.id = p_order_item_id and oi.physical_measurement_required
    ) then v_preparation_item.actual_weight_kg
    else null
  end;

  if v_effective_weight is not null then
    if v_effective_weight < 0 then
      raise exception 'El peso real no puede ser negativo.';
    end if;
    if v_preparation_item.actual_weight_kg is not null
      and v_effective_weight < v_preparation_item.actual_weight_kg
      and length(trim(coalesce(p_note, ''))) < 3 then
      raise exception 'Explica por qué el peso real es menor al peso preparado.';
    end if;
  end if;

  v_result := public.save_qb_matrix_delivery_item_with_weight_v1(
    p_order_item_id,
    p_expected_version,
    p_externally_sourced_quantity,
    p_delivered_quantity,
    p_delivery_check,
    v_effective_weight,
    p_note,
    p_idempotency_key
  );

  if coalesce((v_result ->> 'replayed')::boolean, false) then
    return v_result;
  end if;

  if v_effective_weight is not null and v_base_unit_kg_factor is not null and v_base_unit_kg_factor > 0 then
    v_physical_quantity := round(
      v_effective_weight / v_base_unit_kg_factor,
      6
    );
    update public.qb_order_delivery_items
    set delivered_base_quantity = v_physical_quantity
    where order_item_id = p_order_item_id;

    v_result := v_result || jsonb_build_object(
      'actual_weight_kg', v_effective_weight,
      'delivered_base_quantity', v_physical_quantity,
      'weight_pricing_applied', false
    );
  elsif v_effective_weight is not null then
    v_result := v_result || jsonb_build_object(
      'actual_weight_kg', v_effective_weight,
      'weight_pricing_applied', false
    );
  end if;

  return v_result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.save_qb_matrix_delivery_origin_with_weight_snapshot(p_order_item_id uuid, p_expected_version integer, p_externally_sourced_quantity numeric, p_delivered_quantity numeric, p_delivery_check boolean, p_actual_weight_value numeric, p_actual_weight_unit_id uuid, p_actual_weight_factor_to_kg numeric, p_clear_actual_weight boolean, p_display_unit_id text, p_note text, p_warehouse_base_quantity numeric, p_pending_base_quantity numeric, p_external_definitive_base_quantity numeric, p_review_base_quantity numeric, p_source_origin_confirmed boolean, p_idempotency_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_unit public.qb_units%rowtype;
  v_weight_dimension uuid;
  v_weight_kg numeric(18,6);
  v_result jsonb;
  v_item public.qb_order_delivery_items%rowtype;
  v_previous public.qb_order_delivery_items%rowtype;
  v_prep public.qb_order_preparation_items%rowtype;
  v_pmr boolean := false;
  v_user uuid := auth.uid();
  v_role text;
  v_preserve_weight boolean := false;
  v_saved_weight_value numeric(18,6);
  v_saved_weight_unit_id uuid;
  v_saved_weight_factor_to_kg numeric(18,9);
begin
  if p_clear_actual_weight is null then
    raise exception 'Indica si la medición debe conservarse o borrarse.';
  end if;
  if p_clear_actual_weight and p_actual_weight_value is not null then
    raise exception 'Una medición no puede guardarse y borrarse en la misma solicitud.';
  end if;

  select coalesce(physical_measurement_required, false)
  into v_pmr
  from public.qb_order_items
  where id = p_order_item_id;

  if p_actual_weight_value is null then
    if p_actual_weight_unit_id is not null or p_actual_weight_factor_to_kg is not null
      or p_clear_actual_weight is null then
      raise exception 'La unidad y el factor del peso requieren una medición.';
    end if;
    v_weight_kg := null;
  else
    if p_actual_weight_value < 0 or p_actual_weight_unit_id is null
      or p_actual_weight_factor_to_kg is null or p_actual_weight_factor_to_kg <= 0 then
      raise exception 'Medición de peso incompleta o inválida.';
    end if;
    if v_pmr and p_actual_weight_value = 0 then
      raise exception 'El peso físico real debe ser mayor a cero.';
    end if;
    select id into v_weight_dimension from public.qb_unit_dimensions
      where code = 'peso' and is_active limit 1;
    select * into v_unit from public.qb_units
      where id = p_actual_weight_unit_id and is_active
        and dimension_id = v_weight_dimension;
    if v_unit.id is null or abs(v_unit.conversion_factor_to_base - p_actual_weight_factor_to_kg) > 0.000000001 then
      raise exception 'La unidad de peso ya no coincide con su conversión vigente. Recarga la matriz.';
    end if;
    v_weight_kg := round(p_actual_weight_value * v_unit.conversion_factor_to_base, 6);
  end if;

  select * into v_previous from public.qb_order_delivery_items
    where order_item_id = p_order_item_id for update;
  select * into v_prep from public.qb_order_preparation_items
    where order_item_id = p_order_item_id;

  if p_actual_weight_value is null and not p_clear_actual_weight then
    v_preserve_weight := true;
    if v_previous.id is not null and v_previous.actual_weight_kg is not null then
      v_weight_kg := v_previous.actual_weight_kg;
      v_saved_weight_value := v_previous.actual_weight_value;
      v_saved_weight_unit_id := v_previous.actual_weight_unit_id;
      v_saved_weight_factor_to_kg := v_previous.actual_weight_factor_to_kg;
    elsif v_pmr and v_prep.actual_weight_kg is not null then
      v_weight_kg := v_prep.actual_weight_kg;
      v_saved_weight_value := v_prep.actual_weight_value;
      v_saved_weight_unit_id := v_prep.actual_weight_unit_id;
      v_saved_weight_factor_to_kg := v_prep.actual_weight_factor_to_kg;
    end if;
  else
    v_saved_weight_value := p_actual_weight_value;
    v_saved_weight_unit_id := p_actual_weight_unit_id;
    v_saved_weight_factor_to_kg := p_actual_weight_factor_to_kg;
  end if;

  if v_previous.id is not null and not v_preserve_weight then
    update public.qb_order_delivery_items set actual_weight_value=null,
      actual_weight_unit_id=null, actual_weight_factor_to_kg=null where id=v_previous.id;
  end if;
  v_result := public.save_qb_matrix_delivery_origin_with_unit(
    p_order_item_id, p_expected_version, p_externally_sourced_quantity,
    p_delivered_quantity, p_delivery_check, v_weight_kg, p_display_unit_id,
    p_note, p_warehouse_base_quantity, p_pending_base_quantity,
    p_external_definitive_base_quantity, p_review_base_quantity,
    p_source_origin_confirmed, p_idempotency_key
  );
  select * into v_item from public.qb_order_delivery_items
    where order_item_id = p_order_item_id for update;
  if coalesce((v_result->>'replayed')::boolean, false) then
    update public.qb_order_delivery_items set
      actual_weight_value=v_previous.actual_weight_value,
      actual_weight_unit_id=v_previous.actual_weight_unit_id,
      actual_weight_factor_to_kg=v_previous.actual_weight_factor_to_kg
    where id=v_item.id;
    select * into v_item from public.qb_order_delivery_items where id=v_item.id;
    return v_result || jsonb_build_object('actual_weight_kg',v_item.actual_weight_kg,
      'actual_weight_value',v_item.actual_weight_value,'actual_weight_unit_id',v_item.actual_weight_unit_id,
      'actual_weight_factor_to_kg',v_item.actual_weight_factor_to_kg);
  end if;
  if not coalesce((v_result->>'replayed')::boolean, false) then
    update public.qb_order_delivery_items set
      actual_weight_value = v_saved_weight_value,
      actual_weight_unit_id = v_saved_weight_unit_id,
      actual_weight_factor_to_kg = v_saved_weight_factor_to_kg
    where id = v_item.id;
    select role into v_role from public.profiles where id = v_user and is_active;
    if v_previous.actual_weight_value is distinct from v_saved_weight_value
      or v_previous.actual_weight_unit_id is distinct from v_saved_weight_unit_id
      or v_previous.actual_weight_factor_to_kg is distinct from v_saved_weight_factor_to_kg
      or v_previous.actual_weight_kg is distinct from v_weight_kg then
    insert into public.qb_order_line_change_events(
      order_id, order_item_id, customer_account_id, stage, field_name,
      old_value, new_value, unit_label, actor_id, actor_role,
      correlation_key, idempotency_key
    ) select oi.order_id, oi.id, o.customer_account_id, 'entrega',
      'actual_weight_measurement',
      jsonb_build_object('value', v_previous.actual_weight_value, 'unit_id', v_previous.actual_weight_unit_id,
        'factor_to_kg', v_previous.actual_weight_factor_to_kg),
      jsonb_build_object('value', v_saved_weight_value, 'unit_id', v_saved_weight_unit_id,
        'factor_to_kg', v_saved_weight_factor_to_kg, 'kilograms', v_weight_kg),
      coalesce(v_unit.symbol, 'kg'), v_user, v_role, p_idempotency_key, p_idempotency_key
      from public.qb_order_items oi join public.qb_orders o on o.id = oi.order_id
      where oi.id = p_order_item_id
    on conflict do nothing;
    end if;
  end if;
  select * into v_item from public.qb_order_delivery_items
    where order_item_id = p_order_item_id;
  return v_result || jsonb_build_object('actual_weight_kg', v_item.actual_weight_kg,
    'actual_weight_value', v_item.actual_weight_value, 'actual_weight_unit_id', v_item.actual_weight_unit_id,
    'actual_weight_factor_to_kg', v_item.actual_weight_factor_to_kg);
end;
$function$;

create or replace function public.get_qb_matrix_physical_bases(p_items uuid[])
returns table(order_item_id uuid,unit_id uuid,quantity numeric)
language plpgsql stable security definer set search_path=pg_catalog as $$
begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','inventario','supervisor','entregador'),false) then raise exception 'No tienes permiso para consultar la operación.' using errcode='42501';end if;
 if cardinality(p_items)>2000 then raise exception 'Demasiadas líneas.';end if;
 return query select oi.id,oi.physical_inventory_unit_id,case when public.current_user_role()='entregador' then null::numeric else private.qb_physical_stock(oi.product_id,oi.physical_inventory_unit_id) end
 from public.qb_order_items oi join public.qb_operational_order_items visible on visible.id=oi.id where oi.id=any(p_items) and oi.physical_inventory_unit_id is not null;
end $$;
revoke all on function public.get_qb_matrix_physical_bases(uuid[]) from public,anon;
grant execute on function public.get_qb_matrix_physical_bases(uuid[]) to authenticated;
CREATE OR REPLACE FUNCTION public.get_qb_inventory_kardex(p_date_from date DEFAULT NULL::date, p_date_to date DEFAULT NULL::date, p_product_id uuid DEFAULT NULL::uuid, p_movement_type text DEFAULT 'all'::text, p_search text DEFAULT NULL::text, p_order text DEFAULT 'desc'::text, p_page_size integer DEFAULT 50, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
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
  if p_movement_type is null or p_movement_type not in ('all','entrada','salida','merma','ajuste') then
    raise exception 'El tipo de movimiento no es válido.';
  end if;
  if p_order is null or p_order not in ('asc','desc') then raise exception 'El orden no es válido.'; end if;
  if p_page_size is null or p_page_size not between 1 and 1000 then raise exception 'Tamaño de página no válido.'; end if;
  if p_offset is null or p_offset < 0 then raise exception 'Página no válida.'; end if;
  if length(coalesce(p_search,'')) > 120 then raise exception 'La búsqueda es demasiado larga.'; end if;

  with movement_rows as (
    select
      movement.id::text as id,
      movement.product_id,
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
        when receipt.id is not null then 'Compra / ingreso · ' || coalesce(nullif(receipt.reference_code,''), left(receipt.id::text,8))
        when delivery.id is not null then 'Entrega · ' || coalesce(order_row.public_reference, left(delivery.order_id::text,8))
        else 'Referencia no disponible'
      end as reference,
      case when receipt.id is not null then '/ingresos'
           when delivery.id is not null then '/pedidos'
           else null end as reference_href,
      coalesce(fifo.lots, '[]'::jsonb) as fifo_lots,
      true as affects_stock
    from public.inventory_movements movement
    join public.products product on product.id = movement.product_id
    left join public.qb_product_unit_settings settings on settings.product_id = product.id
    left join public.qb_units unit on unit.id = coalesce(movement.physical_inventory_unit_id, settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
    left join public.profiles profile on profile.id = movement.created_by
    left join public.qb_merchandise_receipt_movements receipt_movement on receipt_movement.inventory_movement_id = movement.id
    left join public.qb_merchandise_receipts receipt on receipt.id = receipt_movement.receipt_id
    left join public.qb_order_delivery_movements delivery on delivery.inventory_movement_id = movement.id
    left join public.qb_orders order_row on order_row.id = delivery.order_id
    left join lateral (
      select jsonb_agg(jsonb_build_object(
        'lot_id', consumption.lot_id,
        'received_at', lot.received_at,
        'quantity', consumption.quantity_consumed,
        'historical_unknown', consumption.lot_id is null
      ) order by lot.received_at nulls first, consumption.created_at, consumption.id) as lots
      from public.inventory_lot_consumptions consumption
      left join public.inventory_lots lot on lot.id = consumption.lot_id
      where consumption.inventory_movement_id = movement.id
    ) fifo on true

    union all

    select
      ('receipt-loss:' || loss.id::text) as id,
      line.product_id,
      line.physical_inventory_unit_id,
      product.name as product_name,
      coalesce(line.base_unit_symbol, unit.symbol, '—') as unit_symbol,
      'merma'::text as movement_type,
      loss.movement_quantity as quantity,
      null::numeric as stock_before,
      null::numeric as stock_after,
      'Merma registrada en recepción'::text as reason,
      receipt.notes,
      loss.created_at,
      profile.full_name as responsible,
      'Compra / ingreso · ' || coalesce(nullif(receipt.reference_code,''), left(receipt.id::text,8)) as reference,
      '/ingresos'::text as reference_href,
      '[]'::jsonb as fifo_lots,
      false as affects_stock
    from public.qb_merchandise_receipt_movements loss
    join public.qb_merchandise_receipts receipt on receipt.id = loss.receipt_id and receipt.status = 'confirmado'
    join public.qb_merchandise_receipt_lines line on line.id = loss.line_id
    join public.products product on product.id = line.product_id
    left join public.qb_product_unit_settings settings on settings.product_id = line.product_id
    left join public.qb_units unit on unit.id = coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
    left join public.profiles profile on profile.id = receipt.confirmed_by
    where loss.movement_role = 'loss' and loss.inventory_movement_id is null
  ), filtered as (
    select row.* from movement_rows row
    where (p_date_from is null or row.created_at >= (p_date_from::timestamp at time zone 'America/La_Paz'))
      and (p_date_to is null or row.created_at < ((p_date_to + 1)::timestamp at time zone 'America/La_Paz'))
      and (p_product_id is null or row.product_id = p_product_id)
      and (p_movement_type = 'all' or row.movement_type = p_movement_type)
      and (nullif(btrim(coalesce(p_search,'')), '') is null or row.product_name ilike '%' || btrim(p_search) || '%')
  ), summary_by_product as (
    select product_id, product_name, unit_symbol, physical_inventory_unit_id,
      sum(quantity) filter (where movement_type = 'entrada') as inbound,
      sum(quantity) filter (where movement_type = 'salida') as outbound,
      sum(quantity) filter (where movement_type = 'merma') as waste,
      sum(case when movement_type = 'ajuste' and stock_before is not null and stock_after is not null then stock_after - stock_before else 0 end) as adjustment,
      count(*) as operations
    from filtered group by product_id, product_name, unit_symbol, physical_inventory_unit_id
  ), page_rows as (
    select * from filtered
    order by case when p_order = 'asc' then created_at end asc,
             case when p_order = 'desc' then created_at end desc,
             id asc
    offset p_offset limit p_page_size
  )
  select jsonb_build_object(
    'total', (select count(*) from filtered),
    'summary', jsonb_build_object(
      'operations', (select count(*) from filtered),
      'products', coalesce((select jsonb_agg(jsonb_build_object(
        'product_id', grouped.product_id,
        'product_name', grouped.product_name,
        'unit_symbol', grouped.unit_symbol,
        'inbound', coalesce(grouped.inbound,0),
        'outbound', coalesce(grouped.outbound,0),
        'waste', coalesce(grouped.waste,0),
        'adjustment', coalesce(grouped.adjustment,0),
        'operations', grouped.operations,
        'physical_inventory_unit_id', grouped.physical_inventory_unit_id,
        'stock_current', case when grouped.physical_inventory_unit_id is null then product.stock_current else private.qb_physical_stock(grouped.product_id,grouped.physical_inventory_unit_id) end
      ) order by grouped.product_name)
        from summary_by_product grouped join public.products product on product.id = grouped.product_id), '[]'::jsonb)
    ),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
      'id', page.id, 'product_id', page.product_id, 'product_name', page.product_name,
      'unit_symbol', page.unit_symbol, 'movement_type', page.movement_type, 'quantity', page.quantity,
      'stock_before', page.stock_before, 'stock_after', page.stock_after, 'reason', page.reason,
      'notes', page.notes, 'created_at', page.created_at, 'responsible', page.responsible,
      'reference', page.reference, 'reference_href', page.reference_href,
      'fifo_lots', page.fifo_lots, 'affects_stock', page.affects_stock
    ) order by case when p_order = 'asc' then page.created_at end asc,
               case when p_order = 'desc' then page.created_at end desc, page.id asc)
      from page_rows page), '[]'::jsonb)
  ) into v_result;
  return v_result;
end;
$function$;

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
  v_old_stock numeric(18, 6);
  v_new_stock numeric(18, 6);
  v_old_stock_after numeric(18, 6);
  v_new_stock_after numeric(18, 6);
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
  if v_line.physical_inventory_unit_id is not null then
    if p_product_id<>v_line.product_id then raise exception 'Una compra con saldo independiente no puede trasladarse a otro producto.';end if;
    perform pg_advisory_xact_lock(hashtextextended(v_line.product_id::text||':'||v_line.physical_inventory_unit_id::text,0));
    v_old_stock:=private.qb_physical_stock(v_line.product_id,v_line.physical_inventory_unit_id);
  else select stock_current into v_old_stock from public.products where id = v_line.product_id;end if;
  if v_old_stock is null then raise exception 'El producto original ya no existe.'; end if;
  if p_product_id = v_line.product_id then v_new_stock := v_old_stock;
  else select stock_current into v_new_stock from public.products where id = p_product_id;
  end if;

  select coalesce(base_inventory_unit_id, inventory_unit_id, base_unit_id)
    into v_expected_base_unit_id from public.qb_product_unit_settings where product_id = p_product_id;
  if v_line.physical_inventory_unit_id is not null then v_expected_base_unit_id:=v_line.physical_inventory_unit_id;end if;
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
  if v_line.physical_inventory_unit_id is null and v_new_base_quantity <> round(v_new_base_quantity, 3) then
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
  if v_line.physical_inventory_unit_id is null and v_old_lot.initial_quantity <> round(v_old_lot.initial_quantity, 3) then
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
        'previous_snapshot_id', v_line.conversion_snapshot_id, 'reason', v_reason, 'actual_quantity',p_effective_quantity,'actual_unit_id',p_effective_unit_id,'actual_unit_symbol',v_effective_unit.symbol,'base_quantity',v_new_base_quantity,'commercial_quantity',p_source_quantity,'commercial_unit',v_source_label),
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
    purchase_rectification_id,physical_inventory_unit_id
  ) values (
    v_reversal_movement_id, v_line.product_id, 'ajuste', v_old_lot.remaining_quantity,
    v_old_stock, v_old_stock_after, 'Rectificación auditada de compra confirmada',
    'Se cierra el lote sustituido. Rectificación ' || v_event_id::text || ': ' || v_reason,
    v_user, v_event_id,v_line.physical_inventory_unit_id
  );
  if v_line.physical_inventory_unit_id is null then update public.products set stock_current = v_old_stock_after where id = v_line.product_id;end if;

  insert into public.inventory_movements(
    id, product_id, movement_type, quantity, stock_before, stock_after, reason, notes, created_by,
    purchase_rectification_id,physical_inventory_unit_id
  ) values (
    v_replacement_movement_id, p_product_id, 'entrada', v_new_base_quantity,
    case when p_product_id = v_line.product_id then v_old_stock_after else v_new_stock end,
    v_new_stock_after, 'Rectificación auditada de compra confirmada',
    'Reposición de lote FIFO rectificado ' || v_event_id::text || ': ' || v_reason,
    v_user, v_event_id,v_line.physical_inventory_unit_id
  );
  if v_line.physical_inventory_unit_id is null then update public.products set stock_current = v_new_stock_after where id = p_product_id;end if;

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

create or replace function public.guard_confirmed_warehouse_purchase_line_rectification()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_receipt_status text;
  v_event_id uuid;
begin
  if tg_op = 'DELETE' then
    if old.is_warehouse_purchase then
      select receipt.status into v_receipt_status
        from public.qb_merchandise_receipts receipt where receipt.id = old.receipt_id;
      if v_receipt_status = 'confirmado' then
        raise exception 'QB_PURCHASE_CONFIRMED_LINE_DELETE_BLOCKED: use la rectificación auditada.';
      end if;
    end if;
    return old;
  end if;

  if old.is_warehouse_purchase then
    select receipt.status into v_receipt_status
      from public.qb_merchandise_receipts receipt where receipt.id = old.receipt_id;
    if v_receipt_status = 'confirmado'
      and row(old.product_id, old.allowed_unit_id, old.source_kind, old.source_unit_id,
              old.product_presentation_id, old.source_label, old.source_quantity,
              old.base_unit_id, old.base_unit_symbol, old.base_quantity,
              old.conversion_factor_to_base, old.unit_cost, old.total_cost,
              old.reference_unit_id, old.reference_price, old.reference_price_origin,
              old.actual_base_quantity_recorded, old.conversion_snapshot_id, old.notes,
              old.is_warehouse_purchase, old.requires_classification, old.receipt_id,old.physical_inventory_unit_id)
        is distinct from
          row(new.product_id, new.allowed_unit_id, new.source_kind, new.source_unit_id,
              new.product_presentation_id, new.source_label, new.source_quantity,
              new.base_unit_id, new.base_unit_symbol, new.base_quantity,
              new.conversion_factor_to_base, new.unit_cost, new.total_cost,
              new.reference_unit_id, new.reference_price, new.reference_price_origin,
              new.actual_base_quantity_recorded, new.conversion_snapshot_id, new.notes,
              new.is_warehouse_purchase, new.requires_classification, new.receipt_id,new.physical_inventory_unit_id) then
      begin
        v_event_id := nullif(current_setting('qb.purchase_rectification_id', true), '')::uuid;
      exception when invalid_text_representation then
        v_event_id := null;
      end;
      if v_event_id is null or not exists (
        select 1 from public.qb_warehouse_purchase_rectifications event
         where event.id = v_event_id and event.line_id = old.id and event.actor_id = auth.uid()
      ) then
        raise exception 'QB_PURCHASE_CONFIRMED_LINE_EDIT_BLOCKED: use la rectificación auditada.';
      end if;
    end if;
  end if;
  return new;
end;
$$;
commit;
