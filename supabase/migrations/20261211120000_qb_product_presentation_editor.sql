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
CREATE OR REPLACE FUNCTION public.save_qb_product_with_units(p_product_id uuid, p_create boolean, p_name text, p_sku text, p_category_id uuid, p_base_unit_id uuid, p_inventory_unit_id uuid, p_price_unit_id uuid, p_stock_min numeric, p_supplier_name text, p_image_url text, p_requires_classification boolean, p_is_sellable boolean, p_catalog_description text, p_catalog_sort_order integer, p_catalog_min_quantity numeric, p_catalog_quantity_step numeric, p_is_active boolean)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_base_unit public.qb_units%rowtype;
  v_inventory_unit public.qb_units%rowtype;
  v_price_unit public.qb_units%rowtype;
  v_legacy_unit_id uuid;
  v_existing_product public.products%rowtype;
  v_existing_base_unit_id uuid;
  v_has_movements boolean := false;
begin
  select profile.role
  into v_role
  from public.profiles profile
  where profile.id = v_user_id
    and profile.is_active = true;

  if v_user_id is null or v_role is null or not coalesce(v_role in ('admin', 'administrador'), false) then
    raise exception 'Solo un administrador puede configurar productos.';
  end if;

  select * into v_base_unit
  from public.qb_units unit
  where unit.id = p_base_unit_id and unit.is_active = true;
  select * into v_inventory_unit
  from public.qb_units unit
  where unit.id = p_inventory_unit_id and unit.is_active = true;
  select * into v_price_unit
  from public.qb_units unit
  where unit.id = p_price_unit_id and unit.is_active = true;

  if v_base_unit.id is null or v_inventory_unit.id is null or v_price_unit.id is null then
    raise exception 'Selecciona unidades operativas activas.';
  end if;

  if upper(replace(trim(v_base_unit.symbol), '.', '')) in ('BS', 'BOB')
    or upper(replace(trim(v_inventory_unit.symbol), '.', '')) in ('BS', 'BOB')
    or upper(replace(trim(v_price_unit.symbol), '.', '')) in ('BS', 'BOB') then
    raise exception 'QB_CURRENCY_IS_NOT_QUANTITY_UNIT: BS representa dinero, no una unidad física.';
  end if;

  if v_base_unit.id <> v_inventory_unit.id
    and v_base_unit.dimension_id <> v_inventory_unit.dimension_id then
    raise exception 'La unidad base y la unidad física de inventario deben coincidir en dimensión.';
  end if;

  -- Price unit can differ from inventory unit when both are weight units, same dimension,
  -- or when weight-based pricing is used on a weight-controlled product.
  if v_base_unit.dimension_id <> v_price_unit.dimension_id
    and private.qb_weight_unit_kg_factor(v_price_unit.code, v_price_unit.name, v_price_unit.symbol) is null then
    raise exception 'Las unidades base, de inventario y de precio deben pertenecer a una dimensión física compatible.';
  end if;

  if p_create then
    select legacy.id into v_legacy_unit_id
    from public.units_of_measure legacy
    where lower(legacy.abbreviation) in (lower(v_base_unit.symbol), lower(v_base_unit.code))
    order by legacy.is_active desc, legacy.id
    limit 1;

    insert into public.products (
      id, name, sku, category_id, unit_id, stock_current, stock_min,
      purchase_price, sale_price, supplier_name, image_url,
      requires_classification, is_sellable, catalog_description,
      catalog_sort_order, catalog_min_quantity, catalog_quantity_step, is_active
    ) values (
      p_product_id, trim(p_name), nullif(trim(coalesce(p_sku, '')), ''), p_category_id,
      v_legacy_unit_id, 0, p_stock_min, 0, 0,
      nullif(trim(coalesce(p_supplier_name, '')), ''), p_image_url,
      p_requires_classification, p_is_sellable,
      nullif(trim(coalesce(p_catalog_description, '')), ''),
      p_catalog_sort_order, p_catalog_min_quantity, p_catalog_quantity_step, p_is_active
    );
  else
    select * into v_existing_product
    from public.products product
    where product.id = p_product_id
    for update;
    if v_existing_product.id is null then
      raise exception 'Producto no encontrado.';
    end if;

    select coalesce(s.base_inventory_unit_id, s.inventory_unit_id, s.base_unit_id)
    into v_existing_base_unit_id
    from public.qb_product_unit_settings s
    where s.product_id = p_product_id;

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

    update public.products
    set name = trim(p_name),
        sku = nullif(trim(coalesce(p_sku, '')), ''),
        category_id = p_category_id,
        stock_min = p_stock_min,
        supplier_name = nullif(trim(coalesce(p_supplier_name, '')), ''),
        image_url = p_image_url,
        requires_classification = p_requires_classification,
        is_sellable = p_is_sellable,
        catalog_description = nullif(trim(coalesce(p_catalog_description, '')), ''),
        catalog_sort_order = p_catalog_sort_order,
        catalog_min_quantity = p_catalog_min_quantity,
        catalog_quantity_step = p_catalog_quantity_step,
        is_active = p_is_active
    where id = p_product_id;
  end if;

  insert into public.qb_product_unit_settings (
    product_id, base_unit_id, inventory_unit_id, base_inventory_unit_id,
    base_price_unit_id, is_classifiable, classification_mode, is_qb_active,
    created_by, updated_by
  ) values (
    p_product_id, v_base_unit.id, v_inventory_unit.id, v_inventory_unit.id,
    v_price_unit.id, p_requires_classification,
    case when p_requires_classification then 'percentage' else 'none' end,
    true, v_user_id, v_user_id
  )
  on conflict (product_id) do update
  set base_unit_id = excluded.base_unit_id,
      inventory_unit_id = excluded.inventory_unit_id,
      base_inventory_unit_id = excluded.base_inventory_unit_id,
      base_price_unit_id = excluded.base_price_unit_id,
      is_classifiable = excluded.is_classifiable,
      classification_mode = excluded.classification_mode,
      is_qb_active = true,
      updated_by = v_user_id;

  insert into public.audit_logs (user_id, action, entity_type, entity_id, metadata)
  values (
    v_user_id,
    case when p_create then 'create_product' else 'update_product' end,
    'product',
    p_product_id,
    jsonb_build_object(
      'name', trim(p_name),
      'sku', nullif(trim(coalesce(p_sku, '')), ''),
      'is_sellable', p_is_sellable,
      'base_unit_id', v_base_unit.id,
      'inventory_unit_id', v_inventory_unit.id,
      'price_unit_id', v_price_unit.id
    )
  );

  return p_product_id;
end;
$function$;

commit;
