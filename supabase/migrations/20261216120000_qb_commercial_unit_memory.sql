begin;
-- A commercial label is not a physical equivalence. No historical row is backfilled.
create or replace function private.remember_qb_commercial_unit(p_product uuid,p_label text,p_order boolean)
returns uuid language plpgsql security definer set search_path=pg_catalog as $$
declare label text:=upper(regexp_replace(trim(p_label),'\s+',' ','g')); settings public.qb_product_unit_settings%rowtype;
 base public.qb_units%rowtype; dimension text; choice uuid; commercial_unit uuid; commercial_dimension uuid; comp record; enabled boolean:=false;
begin
 if label is null or length(label)<1 or length(label)>120 or label ~ '[[:cntrl:]]' then raise exception 'Escribe una unidad comercial válida.'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_product::text||':'||label,0));
 select * into settings from public.qb_product_unit_settings where product_id=p_product and is_qb_active;
 if settings.product_id is null then raise exception 'El producto no tiene una configuración física activa para operar.'; end if;
 select * into base from public.qb_units where id=coalesce(settings.base_inventory_unit_id,settings.inventory_unit_id,settings.base_unit_id) and is_active;
 if base.id is null then raise exception 'La unidad física de inventario no está disponible.'; end if;
 select code into dimension from public.qb_unit_dimensions where id=base.dimension_id and is_active;
 if dimension is null then raise exception 'La dimensión física del inventario no está activa.'; end if;
 -- Prefer a valid approved presentation or physical unit; never replace its factor.
 for choice in select a.id from public.qb_product_allowed_units a
 left join public.qb_product_presentations pr on pr.id=a.presentation_id
 left join public.qb_units u on u.id=a.unit_id
 where a.product_id=p_product and a.usage_context=case when p_order then 'pedido' else 'recepcion' end and a.is_active
 and (upper(trim(pr.symbol))=label or upper(trim(pr.name))=label or upper(trim(u.symbol))=label or upper(trim(u.name))=label)
 order by (a.presentation_id is not null) desc,a.id loop
  if not p_order then return choice; end if;
  select c.* into comp from public.qb_product_allowed_units a join public.products p on p.id=a.product_id
  cross join lateral private.resolve_qb_unit_compatibility(p.id,base.id,p.controls_actual_weight,a.unit_id,a.presentation_id)c where a.id=choice;
  if comp.is_valid then return choice; end if;
 end loop;
 if exists(select 1 from public.qb_product_allowed_units a left join public.qb_units u on u.id=a.unit_id
  left join public.qb_product_presentations pr on pr.id=a.presentation_id where a.product_id=p_product and not a.is_active
  and a.usage_context=case when p_order then 'pedido' else 'recepcion' end
  and (upper(trim(u.symbol))=label or upper(trim(pr.symbol))=label or upper(trim(pr.name))=label)) then
   if p_order then raise exception 'La unidad fue deshabilitada por administración.'; end if;
   return null;
 end if;
 if p_order and dimension<>'peso' then
  raise exception 'El inventario está en %. Para entregar por %, falta conocer cuántas % contiene. Puedes pedir en %; el peso documental no cambia ese saldo.',base.symbol,label,base.symbol,base.symbol;
 end if;
 -- Canonical mass units remain physical units, rather than becoming commercial labels.
 select u.id into commercial_unit from public.qb_units u where u.dimension_id=base.dimension_id and u.is_active
 and (upper(trim(u.symbol))=label or upper(trim(u.name))=label) order by u.id limit 1;
 if commercial_unit is null then
  if exists(select 1 from public.qb_units u join public.qb_unit_dimensions d on d.id=u.dimension_id
   where d.code in ('peso','volumen') and (upper(trim(u.symbol))=label or upper(trim(u.name))=label)) or label in ('BS','BOB') then
   if p_order then raise exception 'La unidad no es compatible con el inventario de este producto.'; end if;
   return null;
  end if;
  insert into public.qb_unit_dimensions(code,name,base_unit_code) values('comercial','Etiquetas comerciales sin equivalencia física','etiqueta') on conflict(code) do nothing;
  select id into commercial_dimension from public.qb_unit_dimensions where code='comercial';
  insert into public.qb_units(dimension_id,code,name,symbol,conversion_factor_to_base,is_base,is_active)
   values(commercial_dimension,'commercial_'||md5(label),label,label,1,false,true)
   on conflict do nothing;
  select id into strict commercial_unit from public.qb_units where dimension_id=commercial_dimension and code='commercial_'||md5(label);
 end if;
 if not exists(select 1 from public.qb_units where id=commercial_unit and is_active) then
  if p_order then raise exception 'La unidad fue deshabilitada por administración.'; end if; return null; end if;
 if p_order and exists(select 1 from public.qb_units where id=commercial_unit and dimension_id=commercial_dimension) then
  -- This enables the existing deferred-measurement path only for this mass-based product.
  update public.products set controls_actual_weight=true where id=p_product and controls_actual_weight is distinct from true returning true into enabled;
 end if;
 select id into choice from public.qb_product_allowed_units where product_id=p_product and unit_id=commercial_unit and usage_context=case when p_order then 'pedido' else 'recepcion' end;
 if choice is not null then
  if not exists(select 1 from public.qb_product_allowed_units where id=choice and is_active) then raise exception 'La unidad fue deshabilitada por administración.'; end if;
  if coalesce(enabled,false) then
   insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata) values(auth.uid(),'remember_qb_commercial_unit','product',p_product,jsonb_build_object('label',label,'allowed_unit_id',choice,'order',true,'fixed_equivalence',false,'enabled_deferred_measurement',true));
  end if;
  return choice;
 end if;
 insert into public.qb_product_allowed_units(product_id,usage_context,unit_id,is_active,is_default)
 values(p_product,case when p_order then 'pedido' else 'recepcion' end,commercial_unit,true,false) returning id into choice;
 insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'remember_qb_commercial_unit','product',p_product,jsonb_build_object('label',label,'allowed_unit_id',choice,'order',p_order,'fixed_equivalence',false,'enabled_deferred_measurement',coalesce(enabled,false)));
 return choice;
end $$;
revoke all on function private.remember_qb_commercial_unit(uuid,text,boolean) from public,anon,authenticated;

create or replace function public.ensure_qb_order_commercial_unit(p_product_id uuid,p_label text)
returns uuid language plpgsql security definer set search_path=pg_catalog as $$
begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','supervisor'),false) then raise exception 'No tienes permiso para crear pedidos.' using errcode='42501'; end if;
 if not exists(select 1 from public.products p join public.qb_product_unit_settings s on s.product_id=p.id where p.id=p_product_id and p.is_active and p.is_sellable and s.is_qb_active and s.is_visible_in_qb_catalog) then raise exception 'Producto no disponible.'; end if;
 return private.remember_qb_commercial_unit(p_product_id,p_label,true);
end $$;
revoke all on function public.ensure_qb_order_commercial_unit(uuid,text) from public,anon;
grant execute on function public.ensure_qb_order_commercial_unit(uuid,text) to authenticated;

create or replace function private.remember_qb_purchase_commercial_unit()
returns trigger language plpgsql security definer set search_path=pg_catalog as $$
begin
 if new.is_warehouse_purchase and new.source_kind='commercial_unmeasured' and auth.uid() is not null then
  perform private.remember_qb_commercial_unit(new.product_id,new.source_label,false);
 end if;
 return new;
end $$;
revoke all on function private.remember_qb_purchase_commercial_unit() from public,anon,authenticated;
drop trigger if exists remember_qb_purchase_commercial_unit on public.qb_merchandise_receipt_lines;
create trigger remember_qb_purchase_commercial_unit after insert or update of source_label,source_kind on public.qb_merchandise_receipt_lines
for each row execute function private.remember_qb_purchase_commercial_unit();

create or replace function public.get_qb_commercial_purchase_observations(p_products uuid[])
returns table(product_id uuid,label text,commercial_quantity numeric,physical_quantity numeric,physical_unit_id uuid,observed_at timestamptz)
language plpgsql stable security definer set search_path=pg_catalog as $$
begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','inventario','supervisor'),false) then raise exception 'No tienes permiso para consultar estas referencias.' using errcode='42501'; end if;
 if cardinality(p_products)>1000 then raise exception 'Demasiados productos.'; end if;
 return query select distinct on(l.product_id,upper(trim(l.source_label))) l.product_id,upper(trim(l.source_label)),l.source_quantity,
 case when l.actual_base_quantity_recorded and d.code='peso' then l.base_quantity else null end,
 l.base_unit_id,l.created_at
 from public.qb_merchandise_receipt_lines l join public.qb_operational_warehouse_purchases visible on visible.id=l.id
 join public.qb_merchandise_receipts r on r.id=l.receipt_id
 join public.qb_units u on u.id=l.base_unit_id join public.qb_unit_dimensions d on d.id=u.dimension_id
 where l.product_id=any(p_products) and l.is_warehouse_purchase and r.status<>'anulado' and l.source_kind='commercial_unmeasured'
 order by l.product_id,upper(trim(l.source_label)),l.created_at desc,l.id desc;
end $$;
revoke all on function public.get_qb_commercial_purchase_observations(uuid[]) from public,anon;
grant execute on function public.get_qb_commercial_purchase_observations(uuid[]) to authenticated;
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

CREATE OR REPLACE FUNCTION public.create_qb_measured_warehouse_purchase_draft(p_purchase jsonb, p_effective_quantity numeric, p_effective_unit_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
 receipt uuid; line public.qb_merchandise_receipt_lines%rowtype;
 observed_value numeric; observed_unit uuid; weight_unit public.qb_units%rowtype; weight_snapshot jsonb;

begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','inventario','supervisor'),false) then
  raise exception 'No tienes permiso para registrar compras.' using errcode='42501'; end if;
 if jsonb_typeof(p_purchase) is distinct from 'object' or ((p_effective_quantity is null) <> (p_effective_unit_id is null)) then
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
end $function$;


create or replace function private.qb_purchase_has_fixed_physical_quantity(p_line uuid)
returns boolean language sql stable security definer set search_path=pg_catalog as $$
 select exists(select 1 from public.qb_merchandise_receipt_lines l
 join public.qb_units b on b.id=l.base_unit_id and b.is_active
 join public.qb_unit_dimensions d on d.id=b.dimension_id and d.is_active
 join public.qb_conversion_snapshots sn on sn.id=l.conversion_snapshot_id and sn.source_id=l.id and sn.source_table='qb_merchandise_receipt_lines'
 left join public.qb_units u on u.id=l.source_unit_id and u.is_active
 left join public.qb_product_presentations p on p.id=l.product_presentation_id and p.product_id=l.product_id and p.is_active and p.allow_purchase
 where l.id=p_line and d.code in ('peso','unidad','volumen') and l.base_quantity>0 and l.source_quantity>0
 and sn.base_unit_id=l.base_unit_id and sn.base_quantity=l.base_quantity and sn.source_quantity=l.source_quantity
 and abs(l.base_quantity-round(l.source_quantity*l.conversion_factor_to_base,6))<=0.000001
 and ((l.source_kind='universal_unit' and u.dimension_id=b.dimension_id
 and exists(select 1 from private.resolve_qb_unit_compatibility(l.product_id,b.id,false,u.id,null)c where c.is_valid and c.mode='known_conversion')
 and abs(l.conversion_factor_to_base-round(u.conversion_factor_to_base/b.conversion_factor_to_base,9))<=0.000000001)
 or (l.source_kind='product_presentation' and p.base_unit_id=b.id and abs(l.conversion_factor_to_base-p.conversion_factor_to_base)<=0.000000001)));
$$;
revoke all on function private.qb_purchase_has_fixed_physical_quantity(uuid) from public,anon,authenticated;
create or replace function public.require_measured_warehouse_purchase_before_stock()
returns trigger language plpgsql security definer set search_path=pg_catalog as $$
begin
 if old.status='borrador' and new.status='confirmado' and exists(
 select 1 from public.qb_merchandise_receipt_lines l where l.receipt_id=new.id and l.is_warehouse_purchase
 and not l.actual_base_quantity_recorded and not private.qb_purchase_has_fixed_physical_quantity(l.id)) then
 raise exception 'Registra la cantidad física útil antes de confirmar esta compra.';
 end if;
 return new;
end $$;


-- Commercial labels must never become a physical inventory basis.
create or replace function private.guard_qb_commercial_inventory_basis()
returns trigger language plpgsql security definer set search_path=pg_catalog as $$
begin
 if exists(select 1 from public.qb_units u join public.qb_unit_dimensions d on d.id=u.dimension_id
 where d.code='comercial' and u.id=any(array[new.base_unit_id,new.inventory_unit_id,new.base_inventory_unit_id])) then
 raise exception 'Una etiqueta comercial no es una unidad física de inventario. Conserva la unidad física del producto.';
 end if;
 return new;
end $$;
revoke all on function private.guard_qb_commercial_inventory_basis() from public,anon,authenticated;
drop trigger if exists guard_qb_commercial_inventory_basis on public.qb_product_unit_settings;
create trigger guard_qb_commercial_inventory_basis before insert or update of base_unit_id,inventory_unit_id,base_inventory_unit_id
on public.qb_product_unit_settings for each row execute function private.guard_qb_commercial_inventory_basis();


-- The generated lexicon cannot be reinterpreted later as a global package factor.
create or replace function private.guard_qb_generated_commercial_unit()
returns trigger language plpgsql security definer set search_path=pg_catalog as $$
begin
 if tg_op='UPDATE' and old.code ~ '^commercial_[0-9a-f]{32}$' then
  if row(new.code,new.dimension_id,new.name,new.symbol,new.conversion_factor_to_base,new.is_base)
    is distinct from row(old.code,old.dimension_id,old.name,old.symbol,old.conversion_factor_to_base,old.is_base) then
   raise exception 'La etiqueta comercial no define una equivalencia. Para aprobar un contenido fijo, usa una presentación de ese producto.';
  end if;
 end if;
 if new.code ~ '^commercial_[0-9a-f]{32}$' and (new.conversion_factor_to_base<>1 or new.is_base or not exists(
 select 1 from public.qb_unit_dimensions where id=new.dimension_id and code='comercial')) then
  raise exception 'La etiqueta comercial no puede convertirse en una unidad física.';
 end if;
 return new;
end $$;
revoke all on function private.guard_qb_generated_commercial_unit() from public,anon,authenticated;
drop trigger if exists guard_qb_generated_commercial_unit on public.qb_units;
create trigger guard_qb_generated_commercial_unit before insert or update on public.qb_units
for each row execute function private.guard_qb_generated_commercial_unit();

commit;
