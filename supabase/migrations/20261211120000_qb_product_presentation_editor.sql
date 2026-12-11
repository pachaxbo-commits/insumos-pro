begin;

-- Statements use the caller's RLS permissions. The product lock serializes
-- configuration changes and makes the presentation and its contexts atomic.
create or replace function public.save_qb_product_presentation(
  p_product_id uuid, p_id uuid, p_expected_updated_at timestamptz,
  p_name text, p_symbol text, p_quantity numeric,
  p_purchase boolean, p_order boolean, p_sale boolean, p_active boolean
) returns uuid language plpgsql security invoker set search_path = pg_catalog as $$
declare
  v_id uuid;
  v_base uuid;
  v_context record;
begin
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador'), false) then
    raise exception 'Se requiere acceso de administrador.' using errcode = '42501';
  end if;

  perform 1 from public.products where id = p_product_id for update;
  select u.id into v_base from public.qb_product_unit_settings s
  join public.qb_units u on u.id = coalesce(s.base_inventory_unit_id, s.inventory_unit_id, s.base_unit_id)
  where s.product_id = p_product_id and u.is_active
    and upper(regexp_replace(u.symbol, '[.[:space:]]', '', 'g')) not in ('BS','BOB')
  for share of s, u;
  if v_base is null then raise exception 'Configura primero la unidad física de inventario.'; end if;

  if coalesce(length(trim(p_name)),0) not between 1 and 100
    or coalesce(length(trim(p_symbol)),0) not between 1 and 24
    or upper(regexp_replace(p_symbol, '[.[:space:]]', '', 'g')) in ('BS','BOB')
    or coalesce(p_quantity,0) not between 0.000001 and 999999999
    or p_quantity <> round(p_quantity,6)
    or (p_active and not (p_purchase or p_order or p_sale)) then
    raise exception 'Revisa el nombre, la equivalencia y los usos de la presentación.';
  end if;

  if exists (
    select 1 from public.qb_product_presentations
    where product_id = p_product_id and id is distinct from p_id
      and upper(trim(symbol)) = upper(trim(p_symbol))
  ) then raise exception 'Ya existe una presentación con ese nombre corto.'; end if;

  if p_id is null then
    insert into public.qb_product_presentations
      (product_id, name, symbol, contained_quantity, contained_unit_id, base_quantity,
       base_unit_id, conversion_factor_to_base, allow_purchase, allow_order, allow_sale,
       is_active, created_by, updated_by)
    values (p_product_id, trim(p_name), upper(trim(p_symbol)), p_quantity, v_base,
      p_quantity, v_base, p_quantity, p_purchase, p_order, p_sale, p_active, auth.uid(), auth.uid())
    returning id into v_id;
  else
    update public.qb_product_presentations
    set name = trim(p_name), symbol = upper(trim(p_symbol)),
        contained_quantity = case when conversion_factor_to_base = p_quantity then contained_quantity else p_quantity end,
        contained_unit_id = case when conversion_factor_to_base = p_quantity then contained_unit_id else v_base end,
        base_quantity = p_quantity, conversion_factor_to_base = p_quantity,
        allow_purchase = p_purchase, allow_order = p_order, allow_sale = p_sale,
        is_active = p_active, updated_by = auth.uid()
    where id = p_id and product_id = p_product_id and base_unit_id = v_base
      and updated_at = p_expected_updated_at
    returning id into v_id;
    if v_id is null then raise exception 'La presentación cambió o usa otra unidad física. Actualiza Productos.'; end if;
  end if;

  -- Recepción ya se sincroniza mediante sync_qb_receiving_presentation_source.
  for v_context in select * from (values ('pedido', p_order), ('venta', p_sale)) as c(context, enabled)
  loop
    if p_active and v_context.enabled then
      insert into public.qb_product_allowed_units
        (product_id, usage_context, presentation_id, created_by, updated_by)
      values (p_product_id, v_context.context, v_id, auth.uid(), auth.uid())
      on conflict (product_id, usage_context, presentation_id) where presentation_id is not null
      do update set is_active = true, updated_by = excluded.updated_by;
    else
      update public.qb_product_allowed_units set is_active = false, updated_by = auth.uid()
      where product_id = p_product_id and presentation_id = v_id
        and usage_context = v_context.context and is_active;
    end if;
  end loop;
  return v_id;
end;
$$;

revoke all on function public.save_qb_product_presentation(uuid,uuid,timestamptz,text,text,numeric,boolean,boolean,boolean,boolean) from public, anon;
grant execute on function public.save_qb_product_presentation(uuid,uuid,timestamptz,text,text,numeric,boolean,boolean,boolean,boolean) to authenticated;

-- Keep the normal product-save RPC separate from the authorized physical-unit
-- correction workflow. Guard both editable unit fields under the product lock.
do $migration$
declare
  v_definition text := pg_get_functiondef(
    'public.save_qb_product_with_units(uuid,boolean,text,text,uuid,uuid,uuid,uuid,numeric,text,text,boolean,boolean,text,integer,numeric,numeric,boolean)'::regprocedure
  );
  v_old text := $old$
    if v_existing_base_unit_id is not null and v_existing_base_unit_id <> v_base_unit.id then
      select exists (
        select 1 from public.inventory_movements m where m.product_id = p_product_id
      ) into v_has_movements;
      if v_has_movements then
        raise exception 'No puedes cambiar la unidad base porque este producto ya tiene movimientos de inventario.';
      end if;
    end if;
$old$;
  v_new text := $new$
    if v_existing_base_unit_id is distinct from v_inventory_unit.id
      or exists (select 1 from public.qb_product_unit_settings s
        where s.product_id = p_product_id and s.base_unit_id is distinct from v_base_unit.id) then
      select exists (
        select 1 from public.inventory_movements m where m.product_id = p_product_id
      ) into v_has_movements;
      if coalesce(v_existing_product.stock_current, 0) <> 0 or v_has_movements then
        raise exception 'El producto tiene saldo o movimientos. Usa la corrección autorizada de unidad física.';
      end if;
    end if;
$new$;
begin
  if strpos(v_definition, v_new) > 0 then return; end if;
  if strpos(v_definition, v_old) = 0 then
    raise exception 'No se encontró la validación de unidad del RPC de Productos.';
  end if;
  execute replace(v_definition, v_old, v_new);
end;
$migration$;

commit;
