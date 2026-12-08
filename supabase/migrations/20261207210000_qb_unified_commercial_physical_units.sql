begin;

-- ============================================================================
-- 1. Ensure canonical SACO commercial unit exists in 'unidad' dimension
-- ============================================================================
insert into public.qb_units (
  dimension_id,
  code,
  name,
  symbol,
  conversion_factor_to_base,
  is_base,
  is_active,
  sort_order
)
select
  dimension.id,
  'saco',
  'Saco',
  'SACO',
  1::numeric,
  false,
  true,
  125
from public.qb_unit_dimensions dimension
where dimension.code = 'unidad'
  and not exists (
    select 1
    from public.qb_units existing
    where existing.dimension_id = dimension.id
      and (lower(existing.code) = 'saco' or upper(trim(existing.symbol)) = 'SACO')
  );

-- ============================================================================
-- 2. Canonical unit classification & compatibility helpers in private schema
-- ============================================================================
create or replace function private.qb_weight_unit_kg_factor(
  p_code text,
  p_name text,
  p_symbol text
)
returns numeric
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select unit.conversion_factor_to_base
  from public.qb_units unit
  join public.qb_unit_dimensions dimension
    on dimension.id = unit.dimension_id
  where dimension.code = 'peso'
    and dimension.is_active
    and unit.is_active
    and (
      (
        nullif(trim(p_code), '') is not null
        and lower(trim(p_code)) not like 'legacy_%'
        and lower(trim(unit.code)) = lower(trim(p_code))
      )
      or (
        nullif(trim(p_name), '') is not null
        and (
          lower(trim(unit.name)) = lower(trim(p_name))
          or lower(trim(unit.name)) = regexp_replace(lower(trim(p_name)), 's$', '')
          or lower(trim(unit.symbol)) = lower(trim(p_name))
        )
      )
      or (
        nullif(trim(p_symbol), '') is not null
        and (
          lower(trim(unit.symbol)) = lower(trim(p_symbol))
          or lower(trim(unit.name)) = lower(trim(p_symbol))
          or lower(trim(unit.name)) = regexp_replace(lower(trim(p_symbol)), 's$', '')
        )
      )
    )
  order by
    case
      when lower(trim(unit.code)) = lower(trim(coalesce(p_code, ''))) then 0
      when lower(trim(unit.symbol)) = lower(trim(coalesce(p_symbol, ''))) then 1
      when lower(trim(unit.name)) = lower(trim(coalesce(p_name, ''))) then 2
      else 3
    end,
    unit.sort_order,
    unit.id
  limit 1;
$$;

revoke all on function private.qb_weight_unit_kg_factor(text, text, text)
from public, anon, authenticated;

create or replace function private.qb_volume_unit_liter_factor(
  p_code text,
  p_name text,
  p_symbol text
)
returns numeric
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select unit.conversion_factor_to_base
  from public.qb_units unit
  join public.qb_unit_dimensions dimension
    on dimension.id = unit.dimension_id
  where dimension.code = 'volumen'
    and dimension.is_active
    and unit.is_active
    and (
      (
        nullif(trim(p_code), '') is not null
        and lower(trim(p_code)) not like 'legacy_%'
        and lower(trim(unit.code)) = lower(trim(p_code))
      )
      or (
        nullif(trim(p_name), '') is not null
        and (
          lower(trim(unit.name)) = lower(trim(p_name))
          or lower(trim(unit.name)) = regexp_replace(lower(trim(p_name)), 's$', '')
          or lower(trim(unit.symbol)) = lower(trim(p_name))
        )
      )
      or (
        nullif(trim(p_symbol), '') is not null
        and (
          lower(trim(unit.symbol)) = lower(trim(p_symbol))
          or lower(trim(unit.name)) = lower(trim(p_symbol))
          or lower(trim(unit.name)) = regexp_replace(lower(trim(p_symbol)), 's$', '')
        )
      )
    )
  order by
    case
      when lower(trim(unit.code)) = lower(trim(coalesce(p_code, ''))) then 0
      when lower(trim(unit.symbol)) = lower(trim(coalesce(p_symbol, ''))) then 1
      else 2
    end,
    unit.sort_order,
    unit.id
  limit 1;
$$;

revoke all on function private.qb_volume_unit_liter_factor(text, text, text)
from public, anon, authenticated;

create or replace function private.qb_normalize_discrete_unit_key(
  p_code text,
  p_name text,
  p_symbol text
)
returns text
language plpgsql
immutable
security definer
set search_path = pg_catalog
as $$
declare
  v_raw text;
begin
  v_raw := coalesce(nullif(trim(p_symbol), ''), nullif(trim(p_name), ''), nullif(trim(p_code), ''), '');
  v_raw := lower(translate(v_raw, 'ÁÉÍÓÚáéíóúÜüÑñ.', 'AEIOUaeiouUuNn'));
  v_raw := trim(regexp_replace(v_raw, '[^a-z0-9@]+', ' ', 'g'));
  return case v_raw
    when 'unidades' then 'unidad'
    when 'unid' then 'unidad'
    when 'und' then 'unidad'
    when 'u' then 'unidad'
    when 'cajas' then 'caja'
    when 'sacos' then 'saco'
    when 'paquetes' then 'paquete'
    when 'bolsas' then 'bolsa'
    when 'bandejas' then 'bandeja'
    when 'amarros' then 'amarro'
    when 'cabezas' then 'cabeza'
    when 'ramos' then 'ramo'
    when 'latas' then 'lata'
    when 'docenas' then 'docena'
    when 'maples' then 'maple'
    when 'sobres' then 'sobre'
    when 'botellas' then 'botella'
    when 'frascos' then 'frasco'
    when 'jabas' then 'jaba'
    when 'bidones' then 'bidon'
    when 'bidon 5 l' then 'bidon'
    when 'tiras' then 'tira'
    when 'barras' then 'barra'
    when 'cargas' then 'carga'
    when 'galones' then 'galon'
    else v_raw
  end;
end;
$$;

revoke all on function private.qb_normalize_discrete_unit_key(text, text, text)
from public, anon, authenticated;

create or replace function private.resolve_qb_unit_compatibility(
  p_product_id uuid,
  p_base_unit_id uuid,
  p_controls_actual_weight boolean,
  p_source_unit_id uuid,
  p_presentation_id uuid
)
returns table(
  is_valid boolean,
  mode text,
  physical_measurement_required boolean,
  conversion_factor numeric(18, 9),
  error_code text,
  error_message text
)
language plpgsql
stable
security definer
set search_path = pg_catalog
as $$
declare
  v_base_unit public.qb_units%rowtype;
  v_base_dim_code text;
  v_source_unit public.qb_units%rowtype;
  v_source_dim_code text;
  v_presentation public.qb_product_presentations%rowtype;
  v_base_kg numeric;
  v_source_kg numeric;
  v_base_l numeric;
  v_source_l numeric;
  v_base_kind text;
  v_source_kind text;
  v_base_discrete text;
  v_source_discrete text;
  v_base_label text;
  v_source_label text;
begin
  select u.* into v_base_unit
  from public.qb_units u
  where u.id = p_base_unit_id and u.is_active = true;

  if v_base_unit.id is null then
    return query select false, 'inactive_or_missing', false, null::numeric(18,9),
      'QB_BASE_UNIT_INVALID', 'La unidad física de inventario del producto no existe o está inactiva.';
    return;
  end if;

  select d.code into v_base_dim_code
  from public.qb_unit_dimensions d
  where d.id = v_base_unit.dimension_id and d.is_active = true;

  v_base_label := coalesce(nullif(trim(v_base_unit.symbol), ''), v_base_unit.name);

  if upper(replace(replace(trim(coalesce(v_base_unit.symbol, '')), '.', ''), ' ', '')) in ('BS', 'BOB') then
    return query select false, 'currency_invalid', false, null::numeric(18,9),
      'QB_CURRENCY_BASE_UNIT',
      format('La unidad base actual (%s) es monetaria y no representa inventario físico. Corrígela a KG, UNIDAD o LITRO antes de operar.', v_base_label);
    return;
  end if;

  if v_base_dim_code = 'peso' then
    v_base_kg := v_base_unit.conversion_factor_to_base;
  elsif v_base_dim_code = 'legacy_dump' then
    v_base_kg := private.qb_weight_unit_kg_factor(v_base_unit.code, v_base_unit.name, v_base_unit.symbol);
  end if;

  if v_base_kg is not null and v_base_kg > 0 then
    v_base_kind := 'weight';
  else
    if v_base_dim_code = 'volumen' then
      v_base_l := v_base_unit.conversion_factor_to_base;
    elsif v_base_dim_code = 'legacy_dump' then
      v_base_l := private.qb_volume_unit_liter_factor(v_base_unit.code, v_base_unit.name, v_base_unit.symbol);
    end if;

    if v_base_l is not null and v_base_l > 0 then
      v_base_kind := 'volume';
    else
      v_base_kind := 'discrete';
      v_base_discrete := private.qb_normalize_discrete_unit_key(v_base_unit.code, v_base_unit.name, v_base_unit.symbol);
    end if;
  end if;

  -- Product presentation branch
  if p_presentation_id is not null then
    select p.* into v_presentation
    from public.qb_product_presentations p
    where p.id = p_presentation_id
      and (p_product_id is null or p.product_id = p_product_id);

    if v_presentation.id is null or not v_presentation.is_active or not v_presentation.allow_order then
      return query select false, 'inactive_or_missing', false, null::numeric(18,9),
        'QB_PRESENTATION_INACTIVE', 'La presentación seleccionada no está activa para pedidos.';
      return;
    end if;

    if v_presentation.conversion_factor_to_base is null or v_presentation.conversion_factor_to_base <= 0 then
      return query select false, 'inactive_or_missing', false, null::numeric(18,9),
        'QB_PRESENTATION_FACTOR_INVALID', 'La presentación tiene un factor de conversión inválido.';
      return;
    end if;

    if v_presentation.base_unit_id <> v_base_unit.id then
      return query select false, 'incompatible_dimension', false, null::numeric(18,9),
        'QB_PRESENTATION_BASE_MISMATCH',
        format('La presentación %s no apunta a la unidad física de inventario (%s) del producto.', v_presentation.symbol, v_base_label);
      return;
    end if;

    return query select true, 'known_conversion', false,
      round(v_presentation.conversion_factor_to_base, 9)::numeric(18,9),
      null::text, null::text;
    return;
  end if;

  -- Universal unit branch
  select u.* into v_source_unit
  from public.qb_units u
  where u.id = p_source_unit_id and u.is_active = true;

  if v_source_unit.id is null then
    return query select false, 'inactive_or_missing', false, null::numeric(18,9),
      'QB_SOURCE_UNIT_INVALID', 'La unidad comercial seleccionada no existe o está inactiva.';
    return;
  end if;

  select d.code into v_source_dim_code
  from public.qb_unit_dimensions d
  where d.id = v_source_unit.dimension_id and d.is_active = true;

  v_source_label := coalesce(nullif(trim(v_source_unit.symbol), ''), v_source_unit.name);

  if upper(replace(replace(trim(coalesce(v_source_unit.symbol, '')), '.', ''), ' ', '')) in ('BS', 'BOB') then
    return query select false, 'currency_invalid', false, null::numeric(18,9),
      'QB_CURRENCY_SOURCE_UNIT',
      format('%s es una unidad monetaria, no una unidad comercial física.', v_source_label);
    return;
  end if;

  if v_source_unit.id = v_base_unit.id then
    return query select true, 'known_conversion', false, 1::numeric(18,9), null::text, null::text;
    return;
  end if;

  if v_source_dim_code = 'peso' then
    v_source_kg := v_source_unit.conversion_factor_to_base;
  elsif v_source_dim_code = 'legacy_dump' then
    v_source_kg := private.qb_weight_unit_kg_factor(v_source_unit.code, v_source_unit.name, v_source_unit.symbol);
  end if;

  if v_source_kg is not null and v_source_kg > 0 then
    v_source_kind := 'weight';
  else
    if v_source_dim_code = 'volumen' then
      v_source_l := v_source_unit.conversion_factor_to_base;
    elsif v_source_dim_code = 'legacy_dump' then
      v_source_l := private.qb_volume_unit_liter_factor(v_source_unit.code, v_source_unit.name, v_source_unit.symbol);
    end if;

    if v_source_l is not null and v_source_l > 0 then
      v_source_kind := 'volume';
    else
      v_source_kind := 'discrete';
      v_source_discrete := private.qb_normalize_discrete_unit_key(v_source_unit.code, v_source_unit.name, v_source_unit.symbol);
    end if;
  end if;

  if v_base_kind = 'weight' and v_source_kind = 'weight' then
    return query select true, 'known_conversion', false,
      round(v_source_kg / v_base_kg, 9)::numeric(18,9),
      null::text, null::text;
    return;
  end if;

  if v_base_kind = 'volume' and v_source_kind = 'volume' then
    return query select true, 'known_conversion', false,
      round(v_source_l / v_base_l, 9)::numeric(18,9),
      null::text, null::text;
    return;
  end if;

  if v_base_kind = 'discrete' and v_source_kind = 'discrete' then
    if v_source_discrete <> '' and v_source_discrete = v_base_discrete then
      return query select true, 'known_conversion', false, 1::numeric(18,9), null::text, null::text;
      return;
    end if;

    if v_base_dim_code is not null
      and v_base_dim_code <> 'legacy_dump'
      and v_source_unit.dimension_id = v_base_unit.dimension_id
      and v_source_unit.conversion_factor_to_base > 0
      and v_base_unit.conversion_factor_to_base > 0
      and (v_source_unit.conversion_factor_to_base <> 1 or v_base_unit.conversion_factor_to_base <> 1)
    then
      return query select true, 'known_conversion', false,
        round(v_source_unit.conversion_factor_to_base / v_base_unit.conversion_factor_to_base, 9)::numeric(18,9),
        null::text, null::text;
      return;
    end if;

    return query select false, 'incompatible_dimension', false, null::numeric(18,9),
      'QB_CONTAINER_REQUIRES_PRESENTATION',
      format('No existe equivalencia fija entre %s y el inventario en %s. Configura una presentación del producto con cuántas %s contiene 1 %s.', v_source_label, v_base_label, v_base_label, v_source_label);
    return;
  end if;

  if v_base_kind = 'weight' and v_source_kind = 'discrete' then
    if coalesce(p_controls_actual_weight, false) then
      return query select true, 'deferred_weight', true, null::numeric(18,9), null::text, null::text;
      return;
    end if;

    return query select false, 'missing_weight_control', false, null::numeric(18,9),
      'QB_DEFERRED_WEIGHT_REQUIRES_CONTROL',
      format('La presentación comercial %s no tiene peso fijo hacia %s. Activa "Controla peso real" en el producto o crea una presentación con equivalencia fija.', v_source_label, v_base_label);
    return;
  end if;

  if v_base_kind = 'discrete' and v_source_kind = 'weight' then
    return query select false, 'incompatible_dimension', false, null::numeric(18,9),
      'QB_WEIGHT_ON_DISCRETE_INVENTORY',
      format('El inventario de este producto se controla en %s (unidades discretas) y no convierte peso (%s) en unidades automáticamente. Solicítalo en %s o cambia la unidad física de inventario si corresponde.', v_base_label, v_source_label, v_base_label);
    return;
  end if;

  return query select false, 'incompatible_dimension', false, null::numeric(18,9),
    'QB_INCOMPATIBLE_UNIT_DIMENSION',
    format('La unidad comercial %s no tiene equivalencia válida hacia el inventario en %s. Configura una presentación con equivalencia explícita.', v_source_label, v_base_label);
end;
$$;

revoke all on function private.resolve_qb_unit_compatibility(uuid, uuid, boolean, uuid, uuid)
from public, anon, authenticated;

-- ============================================================================
-- 3. Enforce compatible order units on product allowed-unit writes & catalog
-- ============================================================================
create or replace function public.enforce_qb_physical_order_unit()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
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
    coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id),
    coalesce(product.controls_actual_weight, false)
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
$$;

create or replace function public.get_qb_public_catalog()
returns table(
  product_id uuid,
  product_name text,
  public_description text,
  image_url text,
  category_id uuid,
  category_name text,
  category_slug text,
  product_sort_order integer,
  category_sort_order integer,
  allowed_unit_id uuid,
  source_kind text,
  source_label text,
  min_quantity numeric,
  quantity_step numeric,
  is_default boolean,
  allowed_sort_order integer
)
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select
    product.id,
    product.name,
    product.catalog_description,
    product.image_url,
    category.id,
    category.name,
    category.catalog_slug,
    coalesce(product.catalog_sort_order, 0),
    coalesce(category.catalog_sort_order, 0),
    allowed.id,
    case
      when allowed.unit_id is not null then 'universal_unit'
      else 'product_presentation'
    end,
    coalesce(unit.symbol, presentation.symbol),
    coalesce(allowed.min_quantity, product.catalog_min_quantity, 1),
    coalesce(allowed.quantity_step, product.catalog_quantity_step, 1),
    allowed.is_default,
    allowed.sort_order
  from public.products product
  join public.qb_product_unit_settings settings
    on settings.product_id = product.id
   and settings.is_qb_active = true
   and settings.is_visible_in_qb_catalog = true
  join public.qb_product_allowed_units allowed
    on allowed.product_id = product.id
   and allowed.usage_context = 'pedido'
   and allowed.is_active = true
  left join public.qb_units unit
    on unit.id = allowed.unit_id
   and unit.is_active = true
  left join public.qb_product_presentations presentation
    on presentation.id = allowed.presentation_id
   and presentation.product_id = product.id
   and presentation.is_active = true
   and presentation.allow_order = true
  left join public.product_categories category
    on category.id = product.category_id
   and category.is_active = true
  cross join lateral private.resolve_qb_unit_compatibility(
    product.id,
    coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id),
    coalesce(product.controls_actual_weight, false),
    allowed.unit_id,
    allowed.presentation_id
  ) compatibility
  where product.is_active = true
    and coalesce(product.is_sellable, true) = true
    and coalesce(product.is_qb_loss_product, false) = false
    and (
      (allowed.unit_id is not null and unit.id is not null) or
      (allowed.presentation_id is not null and presentation.id is not null)
    )
    and compatibility.is_valid = true
  order by
    coalesce(category.catalog_sort_order, 0),
    category.name nulls last,
    coalesce(product.catalog_sort_order, 0),
    product.name,
    allowed.is_default desc,
    allowed.sort_order,
    coalesce(unit.symbol, presentation.symbol);
$$;

-- ============================================================================
-- 4. Product unit saver: allow distinct physical vs pricing unit when valid
--    and guard against disabling weight control on active deferred orders
-- ============================================================================
create or replace function public.save_qb_product_with_units(
  p_product_id uuid,
  p_create boolean,
  p_name text,
  p_sku text,
  p_category_id uuid,
  p_base_unit_id uuid,
  p_inventory_unit_id uuid,
  p_price_unit_id uuid,
  p_stock_min numeric,
  p_supplier_name text,
  p_image_url text,
  p_requires_classification boolean,
  p_is_sellable boolean,
  p_catalog_description text,
  p_catalog_sort_order integer,
  p_catalog_min_quantity numeric,
  p_catalog_quantity_step numeric,
  p_is_active boolean
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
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

    if v_existing_base_unit_id is not null and v_existing_base_unit_id <> v_base_unit.id then
      select exists (
        select 1 from public.inventory_movements m where m.product_id = p_product_id
      ) into v_has_movements;
      if v_has_movements then
        raise exception 'No puedes cambiar la unidad base porque este producto ya tiene movimientos de inventario.';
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
$$;

create or replace function public.save_qb_product_with_units(
  p_product_id uuid,
  p_create boolean,
  p_name text,
  p_sku text,
  p_category_id uuid,
  p_base_unit_id uuid,
  p_inventory_unit_id uuid,
  p_price_unit_id uuid,
  p_stock_min numeric,
  p_supplier_name text,
  p_image_url text,
  p_requires_classification boolean,
  p_is_sellable boolean,
  p_catalog_description text,
  p_catalog_sort_order integer,
  p_catalog_min_quantity numeric,
  p_catalog_quantity_step numeric,
  p_is_active boolean,
  p_matrix_color text,
  p_controls_actual_weight boolean
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_product_id uuid;
  v_old_control boolean;
  v_base_unit public.qb_units%rowtype;
  v_price_unit public.qb_units%rowtype;
begin
  select * into v_base_unit from public.qb_units where id = p_base_unit_id;
  select * into v_price_unit from public.qb_units where id = p_price_unit_id;

  if v_base_unit.id is not null and v_price_unit.id is not null
    and private.qb_weight_unit_kg_factor(v_base_unit.code, v_base_unit.name, v_base_unit.symbol) is null
    and private.qb_weight_unit_kg_factor(v_price_unit.code, v_price_unit.name, v_price_unit.symbol) is not null
    and not coalesce(p_controls_actual_weight, false) then
    raise exception 'QB_WEIGHT_PRICE_REQUIRES_CONTROL: Activa el control de peso real antes de usar una unidad de precio por peso en un producto controlado por unidades.';
  end if;

  if not p_create then
    select controls_actual_weight
    into v_old_control
    from public.products
    where id = p_product_id;

    if coalesce(v_old_control, false) and not coalesce(p_controls_actual_weight, false) then
      if exists (
        select 1
        from public.qb_order_items oi
        join public.qb_orders o on o.id = oi.order_id
        where oi.product_id = p_product_id
          and oi.physical_measurement_required = true
          and o.status in ('pendiente_preparacion', 'en_preparacion', 'preparado')
      ) then
        raise exception 'No puedes desactivar el control de peso real mientras existan pedidos abiertos con medición de peso diferido.';
      end if;
    end if;
  end if;

  v_product_id := public.save_qb_product_with_units(
    p_product_id,
    p_create,
    p_name,
    p_sku,
    p_category_id,
    p_base_unit_id,
    p_inventory_unit_id,
    p_price_unit_id,
    p_stock_min,
    p_supplier_name,
    p_image_url,
    p_requires_classification,
    p_is_sellable,
    p_catalog_description,
    p_catalog_sort_order,
    p_catalog_min_quantity,
    p_catalog_quantity_step,
    p_is_active,
    p_matrix_color
  );

  update public.products
  set controls_actual_weight = coalesce(p_controls_actual_weight, false)
  where id = v_product_id;

  if p_create
    or v_old_control is distinct from coalesce(p_controls_actual_weight, false)
  then
    insert into public.audit_logs (
      user_id,
      action,
      entity_type,
      entity_id,
      metadata
    )
    values (
      auth.uid(),
      'set_qb_product_actual_weight_control',
      'product',
      v_product_id,
      jsonb_build_object(
        'old_value', v_old_control,
        'new_value', coalesce(p_controls_actual_weight, false)
      )
    );
  end if;

  return v_product_id;
end;
$$;

-- ============================================================================
-- 5. Unified Order Writers & Editors (Internal, Registered Catalog, Guest, Admin)
-- ============================================================================
create or replace function private.insert_qb_internal_catalog_order(
  p_order_mode text,
  p_customer_account_id uuid,
  p_customer_location_id uuid,
  p_business_name text,
  p_full_name text,
  p_phone text,
  p_email text,
  p_address text,
  p_location_label text,
  p_location_reference text,
  p_customer_notes text,
  p_items jsonb,
  p_idempotency_key text
)
returns table(created_order_id uuid, order_reference text, result_code text)
language plpgsql
security definer
set search_path = pg_catalog
as $$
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
      coalesce(product.controls_actual_weight, false) as controls_actual_weight,
      coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as base_unit_id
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
      coalesce(product.controls_actual_weight, false) as controls_actual_weight,
      coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as base_unit_id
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
$$;

create or replace function public.create_qb_catalog_order(
  p_location_id uuid,
  p_customer_notes text,
  p_items jsonb,
  p_idempotency_key text
)
returns table(created_order_id uuid, order_reference text, result_code text)
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_user_id uuid := auth.uid();
  v_customer public.customer_accounts%rowtype;
  v_location public.qb_customer_locations%rowtype;
  v_existing public.qb_orders%rowtype;
  v_order_id uuid;
  v_reference text;
  v_item jsonb;
  v_product record;
  v_allowed record;
  v_base_unit record;
  v_source_unit record;
  v_presentation record;
  v_comp record;
  v_quantity numeric(18, 6);
  v_base_quantity numeric(18, 6);
  v_factor numeric(18, 9);
  v_item_id uuid;
  v_snapshot_id uuid;
  v_sort_order integer := 0;
  v_seen_products uuid[] := '{}';
begin
  created_order_id := null;
  order_reference := null;
  result_code := 'invalid_request';

  if v_user_id is null then
    result_code := 'unauthenticated';
    return next;
    return;
  end if;

  if p_idempotency_key is null or p_idempotency_key !~ '^[0-9a-fA-F-]{32,64}$' then
    result_code := 'invalid_idempotency';
    return next;
    return;
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text || ':' || p_idempotency_key, 0));

  select *
  into v_customer
  from public.customer_accounts
  where id = v_user_id
    and is_active = true;

  if not found then
    result_code := 'missing_customer';
    return next;
    return;
  end if;

  select *
  into v_existing
  from public.qb_orders
  where customer_account_id = v_user_id
    and idempotency_key = p_idempotency_key
  limit 1;

  if found then
    created_order_id := v_existing.id;
    order_reference := v_existing.public_reference;
    result_code := 'already_created';
    return next;
    return;
  end if;

  select *
  into v_location
  from public.qb_customer_locations
  where id = p_location_id
    and customer_account_id = v_user_id
    and is_active = true;

  if not found then
    result_code := 'invalid_location';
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

  v_reference := 'QB-' || to_char(now(), 'YYYYMMDD') || '-' ||
    upper(substr(replace(extensions.gen_random_uuid()::text, '-', ''), 1, 6));

  insert into public.qb_orders (
    public_reference,
    customer_account_id,
    customer_location_id,
    customer_notes,
    customer_snapshot,
    location_snapshot,
    idempotency_key
  )
  values (
    v_reference,
    v_user_id,
    v_location.id,
    nullif(trim(coalesce(p_customer_notes, '')), ''),
    jsonb_build_object(
      'business_name', v_customer.business_name,
      'full_name', coalesce(v_customer.responsible_name, v_customer.full_name),
      'email', v_customer.email,
      'phone', v_customer.phone
    ),
    jsonb_build_object(
      'label', v_location.label,
      'address', v_location.address,
      'reference', v_location.reference,
      'phone', v_location.phone
    ),
    p_idempotency_key
  )
  returning id into v_order_id;

  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_sort_order := v_sort_order + 1;
    v_quantity := nullif(v_item ->> 'quantity', '')::numeric;

    if v_quantity is null or v_quantity <= 0 or v_quantity > 10000 then
      raise exception 'Cantidad solicitada invalida.';
    end if;

    if abs(v_quantity * 1000 - round(v_quantity * 1000)) > 0.000001 then
      raise exception 'Cada cantidad admite como maximo tres decimales.';
    end if;

    select
      product.id,
      product.name,
      product.is_sellable,
      product.requires_classification,
      coalesce(product.controls_actual_weight, false) as controls_actual_weight,
      coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as base_unit_id,
      settings.is_qb_active,
      settings.is_visible_in_qb_catalog
    into v_product
    from public.products product
    join public.qb_product_unit_settings settings on settings.product_id = product.id
    where product.id = (v_item ->> 'product_id')::uuid
      and product.is_active = true
      and coalesce(product.is_sellable, true) = true
      and not coalesce(product.is_qb_loss_product, false)
      and settings.is_qb_active = true
      and settings.is_visible_in_qb_catalog = true;

    if not found then
      raise exception 'Producto no disponible en el catalogo QB.';
    end if;

    if v_product.id = any(v_seen_products) then
      raise exception 'El pedido contiene un producto repetido.';
    end if;

    v_seen_products := array_append(v_seen_products, v_product.id);

    select *
    into v_allowed
    from public.qb_product_allowed_units allowed
    where allowed.id = (v_item ->> 'allowed_unit_id')::uuid
      and allowed.product_id = v_product.id
      and allowed.usage_context = 'pedido'
      and allowed.is_active = true;

    if not found then
      raise exception 'Unidad de pedido no permitida.';
    end if;

    if coalesce(v_allowed.min_quantity, 0) > 0 and v_quantity < v_allowed.min_quantity then
      raise exception 'Cantidad menor al minimo permitido.';
    end if;

    if coalesce(v_allowed.quantity_step, 0) > 0
      and abs(((v_quantity - coalesce(v_allowed.min_quantity, v_allowed.quantity_step)) / v_allowed.quantity_step)
        - round((v_quantity - coalesce(v_allowed.min_quantity, v_allowed.quantity_step)) / v_allowed.quantity_step)) > 0.000001
    then
      raise exception 'Cantidad no coincide con el incremento permitido.';
    end if;

    select *
    into v_base_unit
    from public.qb_units unit
    where unit.id = v_product.base_unit_id
      and unit.is_active = true;

    if not found then
      raise exception 'Unidad base QB no disponible.';
    end if;

    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      v_product.id,
      v_base_unit.id,
      v_product.controls_actual_weight,
      v_allowed.unit_id,
      v_allowed.presentation_id
    );

    if not coalesce(v_comp.is_valid, false) then
      raise exception '%', coalesce(v_comp.error_message, 'Unidad de pedido no disponible.');
    end if;

    if v_allowed.unit_id is not null then
      select *
      into v_source_unit
      from public.qb_units unit
      where unit.id = v_allowed.unit_id
        and unit.is_active = true;

      if not found then
        raise exception 'Unidad de pedido no disponible.';
      end if;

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
      select *
      into v_presentation
      from public.qb_product_presentations presentation
      where presentation.id = v_allowed.presentation_id
        and presentation.product_id = v_product.id
        and presentation.is_active = true
        and presentation.allow_order = true;

      if not found then
        raise exception 'Presentacion de pedido no disponible.';
      end if;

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
$$;

create or replace function public.create_qb_guest_catalog_order(
  p_business_name text,
  p_full_name text,
  p_phone text,
  p_phone_normalized text,
  p_email text,
  p_address text,
  p_latitude text,
  p_longitude text,
  p_label text,
  p_reference text,
  p_google_place_id text,
  p_customer_notes text,
  p_items jsonb,
  p_idempotency_key text,
  p_request_payload_hash text,
  p_request_fingerprint_hash text,
  p_phone_hash text
)
returns table(
  created_order_id uuid,
  order_reference text,
  order_status text,
  order_created_at timestamp with time zone,
  result_code text
)
language plpgsql
security definer
set search_path = pg_catalog, extensions, private
as $$
declare
  v_business_name text := trim(coalesce(p_business_name, ''));
  v_full_name text := trim(coalesce(p_full_name, ''));
  v_phone text := trim(coalesce(p_phone, ''));
  v_phone_normalized text := trim(coalesce(p_phone_normalized, ''));
  v_email text := nullif(lower(trim(coalesce(p_email, ''))), '');
  v_address text := trim(coalesce(p_address, ''));
  v_label text := nullif(trim(coalesce(p_label, '')), '');
  v_reference_note text := nullif(trim(coalesce(p_reference, '')), '');
  v_google_place_id text := nullif(trim(coalesce(p_google_place_id, '')), '');
  v_customer_notes text := nullif(trim(coalesce(p_customer_notes, '')), '');
  v_latitude numeric;
  v_longitude numeric;
  v_idempotency record;
  v_order_id uuid;
  v_reference text;
  v_created_status text;
  v_created_at timestamptz;
  v_item jsonb;
  v_product record;
  v_allowed record;
  v_base_unit record;
  v_source_unit record;
  v_presentation record;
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
  v_attempt_count integer;
  v_fingerprint_lock bigint;
  v_phone_lock bigint;
  v_first_rate_lock bigint;
  v_second_rate_lock bigint;
begin
  created_order_id := null;
  order_reference := null;
  order_status := null;
  order_created_at := null;
  result_code := 'invalid_request';

  if p_idempotency_key is null
    or p_idempotency_key !~ '^[0-9a-fA-F-]{32,64}$' then
    result_code := 'invalid_idempotency';
    return next;
    return;
  end if;

  if p_request_payload_hash is null
    or p_request_payload_hash !~ '^[0-9a-f]{64}$' then
    result_code := 'invalid_payload_hash';
    return next;
    return;
  end if;

  if p_request_fingerprint_hash is null
    or p_request_fingerprint_hash !~ '^[0-9a-f]{64}$'
    or p_phone_hash is null
    or p_phone_hash !~ '^[0-9a-f]{64}$' then
    result_code := 'invalid_request';
    return next;
    return;
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('qb-guest:' || p_idempotency_key, 0)
  );

  select
    idempotency.request_payload_hash,
    orders.id,
    orders.public_reference,
    orders.status,
    orders.created_at
  into v_idempotency
  from private.qb_guest_order_idempotency idempotency
  join public.qb_orders orders
    on orders.id = idempotency.order_id
   and orders.order_mode = 'guest'
  where idempotency.idempotency_key = p_idempotency_key;

  if found then
    if v_idempotency.request_payload_hash <> p_request_payload_hash then
      result_code := 'idempotency_conflict';
      return next;
      return;
    end if;

    created_order_id := v_idempotency.id;
    order_reference := v_idempotency.public_reference;
    order_status := v_idempotency.status;
    order_created_at := v_idempotency.created_at;
    result_code := 'already_created';
    return next;
    return;
  end if;

  v_fingerprint_lock := hashtextextended(
    'qb-guest-rate:' || p_request_fingerprint_hash,
    0
  );
  v_phone_lock := hashtextextended(
    'qb-guest-rate:' || p_phone_hash,
    0
  );
  v_first_rate_lock := least(v_fingerprint_lock, v_phone_lock);
  v_second_rate_lock := greatest(v_fingerprint_lock, v_phone_lock);

  perform pg_advisory_xact_lock(v_first_rate_lock);
  if v_second_rate_lock <> v_first_rate_lock then
    perform pg_advisory_xact_lock(v_second_rate_lock);
  end if;

  delete from private.qb_guest_order_rate_limits
  where attempted_at < now() - interval '7 days';

  select greatest(
    count(*) filter (
      where attempts.request_fingerprint_hash = p_request_fingerprint_hash
    ),
    count(*) filter (
      where attempts.phone_hash = p_phone_hash
    )
  )
  into v_attempt_count
  from private.qb_guest_order_rate_limits attempts
  where attempts.attempted_at >= now() - interval '15 minutes';

  if v_attempt_count >= 5 then
    result_code := 'rate_limited';
    return next;
    return;
  end if;

  insert into private.qb_guest_order_rate_limits (
    request_fingerprint_hash,
    phone_hash
  ) values (
    p_request_fingerprint_hash,
    p_phone_hash
  );

  if length(v_business_name) < 2 or length(v_business_name) > 120
    or length(v_full_name) < 2 or length(v_full_name) > 120
    or length(v_phone) < 7 or length(v_phone) > 25
    or v_phone_normalized !~ '^\+?[0-9]{7,15}$'
    or (v_email is not null and (
      length(v_email) > 254
      or v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
    )) then
    result_code := 'invalid_contact';
    return next;
    return;
  end if;

  if length(v_address) < 5 or length(v_address) > 300
    or (v_label is not null and length(v_label) > 80)
    or (v_label is not null and length(v_label) < 2)
    or (v_reference_note is not null and length(v_reference_note) > 300)
    or (v_google_place_id is not null and length(v_google_place_id) > 200)
    or ((p_latitude is null) <> (p_longitude is null))
    or (p_latitude is not null and trim(p_latitude) !~ '^-?[0-9]+(\.[0-9]+)?$')
    or (p_longitude is not null and trim(p_longitude) !~ '^-?[0-9]+(\.[0-9]+)?$')
    or (p_latitude is null and v_google_place_id is not null) then
    result_code := 'invalid_location';
    return next;
    return;
  end if;

  if p_latitude is not null then
    v_latitude := trim(p_latitude)::numeric;
    v_longitude := trim(p_longitude)::numeric;

    if v_latitude < -90 or v_latitude > 90
      or v_longitude < -180 or v_longitude > 180 then
      result_code := 'invalid_location';
      return next;
      return;
    end if;
  else
    v_latitude := null;
    v_longitude := null;
    v_google_place_id := null;
  end if;

  if v_customer_notes is not null and length(v_customer_notes) > 1000 then
    result_code := 'invalid_notes';
    return next;
    return;
  end if;

  if p_items is null
    or jsonb_typeof(p_items) <> 'array'
    or jsonb_array_length(p_items) = 0 then
    result_code := 'empty_cart';
    return next;
    return;
  end if;

  if jsonb_array_length(p_items) > 30 then
    result_code := 'too_many_items';
    return next;
    return;
  end if;

  -- First pass: validate items before creating order header
  for v_item in select * from jsonb_array_elements(p_items)
  loop
    if jsonb_typeof(v_item) <> 'object'
      or not coalesce((v_item ->> 'product_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$', false)
      or not coalesce((v_item ->> 'allowed_unit_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$', false) then
      result_code := 'invalid_items';
      return next;
      return;
    end if;

    if not coalesce((v_item ->> 'quantity') ~ '^[0-9]+(\.[0-9]+)?$', false) then
      result_code := 'invalid_quantity';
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

    if length(trim(coalesce(v_item ->> 'notes', ''))) > 500 then
      result_code := 'invalid_items';
      return next;
      return;
    end if;

    select
      product.id,
      coalesce(product.controls_actual_weight, false) as controls_actual_weight,
      coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as base_unit_id
    into v_product
    from public.products product
    join public.qb_product_unit_settings settings
      on settings.product_id = product.id
    where product.id = v_product_id
      and product.is_active = true
      and coalesce(product.is_sellable, true) = true
      and not coalesce(product.is_qb_loss_product, false)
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

    if not found then
      result_code := 'unit_unavailable';
      return next;
      return;
    end if;

    if coalesce(v_allowed.min_quantity, 0) > 0
      and v_quantity < v_allowed.min_quantity then
      result_code := 'invalid_quantity';
      return next;
      return;
    end if;

    if coalesce(v_allowed.quantity_step, 0) > 0
      and abs(((v_quantity - coalesce(v_allowed.min_quantity, v_allowed.quantity_step)) / v_allowed.quantity_step)
        - round((v_quantity - coalesce(v_allowed.min_quantity, v_allowed.quantity_step)) / v_allowed.quantity_step)) > 0.000001 then
      result_code := 'invalid_quantity';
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
      result_code := 'unit_unavailable';
      return next;
      return;
    end if;
  end loop;

  v_reference := 'QB-' || to_char(now(), 'YYYYMMDD') || '-' ||
    upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));

  insert into public.qb_orders (
    public_reference,
    order_mode,
    customer_account_id,
    customer_location_id,
    customer_notes,
    customer_snapshot,
    location_snapshot,
    idempotency_key
  ) values (
    v_reference,
    'guest',
    null,
    null,
    v_customer_notes,
    jsonb_build_object(
      'business_name', v_business_name,
      'full_name', v_full_name,
      'phone', v_phone,
      'phone_normalized', v_phone_normalized,
      'email', v_email
    ),
    jsonb_build_object(
      'label', v_label,
      'address', v_address,
      'latitude', v_latitude,
      'longitude', v_longitude,
      'google_place_id', v_google_place_id,
      'reference', v_reference_note
    ),
    p_idempotency_key
  )
  returning id, status, created_at
  into v_order_id, v_created_status, v_created_at;

  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_sort_order := v_sort_order + 1;
    v_product_id := (v_item ->> 'product_id')::uuid;
    v_allowed_unit_id := (v_item ->> 'allowed_unit_id')::uuid;
    v_quantity := (v_item ->> 'quantity')::numeric;

    select
      product.id,
      coalesce(product.controls_actual_weight, false) as controls_actual_weight,
      coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as base_unit_id
    into strict v_product
    from public.products product
    join public.qb_product_unit_settings settings
      on settings.product_id = product.id
    where product.id = v_product_id;

    select *
    into strict v_allowed
    from public.qb_product_allowed_units allowed
    where allowed.id = v_allowed_unit_id;

    select *
    into strict v_base_unit
    from public.qb_units unit
    where unit.id = v_product.base_unit_id
      and unit.is_active = true;

    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      v_product.id,
      v_base_unit.id,
      v_product.controls_actual_weight,
      v_allowed.unit_id,
      v_allowed.presentation_id
    );

    if v_allowed.unit_id is not null then
      select *
      into strict v_source_unit
      from public.qb_units unit
      where unit.id = v_allowed.unit_id
        and unit.is_active = true;

      if v_comp.physical_measurement_required then
        insert into public.qb_order_items (
          order_id, product_id, allowed_unit_id, source_kind,
          source_unit_id, source_label, requested_quantity,
          base_unit_id, base_unit_symbol, base_quantity,
          conversion_factor_to_base, customer_notes, sort_order,
          physical_measurement_required
        ) values (
          v_order_id, v_product.id, v_allowed.id, 'universal_unit',
          v_source_unit.id, v_source_unit.symbol, v_quantity,
          v_base_unit.id, v_base_unit.symbol, null,
          null, nullif(trim(coalesce(v_item ->> 'notes', '')), ''), v_sort_order,
          true
        );
        continue;
      end if;

      v_factor := v_comp.conversion_factor;
      v_base_quantity := round(v_quantity * v_factor, 6);

      insert into public.qb_order_items (
        order_id, product_id, allowed_unit_id, source_kind,
        source_unit_id, source_label, requested_quantity,
        base_unit_id, base_unit_symbol, base_quantity,
        conversion_factor_to_base, customer_notes, sort_order,
        physical_measurement_required
      ) values (
        v_order_id, v_product.id, v_allowed.id, 'universal_unit',
        v_source_unit.id, v_source_unit.symbol, v_quantity,
        v_base_unit.id, v_base_unit.symbol, v_base_quantity,
        v_factor, nullif(trim(coalesce(v_item ->> 'notes', '')), ''), v_sort_order,
        false
      )
      returning id into v_item_id;

      insert into public.qb_conversion_snapshots (
        source_table, source_id, product_id, dimension_code,
        source_kind, source_unit_id, source_label, source_quantity,
        base_unit_id, base_unit_symbol, base_quantity,
        conversion_factor_to_base, snapshot, created_by
      ) values (
        'qb_order_items', v_item_id, v_product.id, 'pedido',
        'universal_unit', v_source_unit.id, v_source_unit.symbol, v_quantity,
        v_base_unit.id, v_base_unit.symbol, v_base_quantity,
        v_factor,
        jsonb_build_object('allowed_unit_id', v_allowed.id, 'unit_name', v_source_unit.name),
        null
      )
      returning id into v_snapshot_id;
    else
      select *
      into strict v_presentation
      from public.qb_product_presentations presentation
      where presentation.id = v_allowed.presentation_id
        and presentation.product_id = v_product.id
        and presentation.is_active = true
        and presentation.allow_order = true;

      v_factor := v_comp.conversion_factor;
      v_base_quantity := round(v_quantity * v_factor, 6);

      insert into public.qb_order_items (
        order_id, product_id, allowed_unit_id, source_kind,
        product_presentation_id, source_label, requested_quantity,
        base_unit_id, base_unit_symbol, base_quantity,
        conversion_factor_to_base, customer_notes, sort_order,
        physical_measurement_required
      ) values (
        v_order_id, v_product.id, v_allowed.id, 'product_presentation',
        v_presentation.id, v_presentation.symbol, v_quantity,
        v_base_unit.id, v_base_unit.symbol, v_base_quantity,
        v_factor, nullif(trim(coalesce(v_item ->> 'notes', '')), ''), v_sort_order,
        false
      )
      returning id into v_item_id;

      insert into public.qb_conversion_snapshots (
        source_table, source_id, product_id, dimension_code,
        source_kind, product_presentation_id, source_label, source_quantity,
        base_unit_id, base_unit_symbol, base_quantity,
        conversion_factor_to_base, snapshot, created_by
      ) values (
        'qb_order_items', v_item_id, v_product.id, 'pedido',
        'product_presentation', v_presentation.id, v_presentation.symbol, v_quantity,
        v_base_unit.id, v_base_unit.symbol, v_base_quantity,
        v_factor,
        jsonb_build_object('allowed_unit_id', v_allowed.id, 'presentation_name', v_presentation.name),
        null
      )
      returning id into v_snapshot_id;
    end if;

    update public.qb_order_items
    set conversion_snapshot_id = v_snapshot_id
    where id = v_item_id;
  end loop;

  insert into private.qb_guest_order_idempotency (
    idempotency_key,
    request_payload_hash,
    order_id
  ) values (
    p_idempotency_key,
    p_request_payload_hash,
    v_order_id
  );

  created_order_id := v_order_id;
  order_reference := v_reference;
  order_status := v_created_status;
  order_created_at := v_created_at;
  result_code := 'created';
  return next;
end;
$$;

create or replace function public.admin_update_qb_internal_order(
  p_order_id uuid,
  p_expected_updated_at timestamp with time zone,
  p_customer_notes text,
  p_operational_date date,
  p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_order public.qb_orders%rowtype;
  v_item jsonb;
  v_product record;
  v_allowed public.qb_product_allowed_units%rowtype;
  v_base_unit public.qb_units%rowtype;
  v_source_unit public.qb_units%rowtype;
  v_presentation public.qb_product_presentations%rowtype;
  v_comp record;
  v_product_id uuid;
  v_allowed_unit_id uuid;
  v_quantity numeric(18,6);
  v_factor numeric(18,9);
  v_validated jsonb := '[]'::jsonb;
  v_seen_products uuid[] := '{}';
  v_sort_order integer := 0;
  v_item_id uuid;
  v_snapshot_id uuid;
  v_old_snapshot_ids uuid[];
  v_position integer;
  v_current_date date := (now() at time zone 'America/La_Paz')::date;
  v_updated_at timestamptz;
begin
  select profile.role
  into v_role
  from public.profiles profile
  where profile.id = v_user_id
    and profile.is_active = true;

  if v_user_id is null or not coalesce(v_role in ('admin', 'administrador', 'supervisor'), false) then
    raise exception 'Solo administracion puede editar pedidos.';
  end if;

  if p_operational_date is null or p_operational_date < v_current_date then
    raise exception 'La fecha de entrega no puede ser anterior a hoy.';
  end if;
  if p_customer_notes is not null
    and length(trim(p_customer_notes)) > 1000 then
    raise exception 'Las notas generales superan el limite permitido.';
  end if;
  if p_items is null
    or jsonb_typeof(p_items) <> 'array'
    or jsonb_array_length(p_items) = 0
    or jsonb_array_length(p_items) > 30 then
    raise exception 'El pedido debe incluir entre 1 y 30 productos.';
  end if;

  select *
  into v_order
  from public.qb_orders orders
  where orders.id = p_order_id
  for update;

  if v_order.id is null then
    raise exception 'Pedido no encontrado.';
  end if;
  if v_role = 'supervisor' and exists (
    select 1 from public.qb_order_items i
    where i.order_id = v_order.id and i.order_input_mode = 'amount_bs'
  ) then
    raise exception 'Supervisor solo puede editar pedidos por cantidad.';
  end if;
  if v_order.updated_at is distinct from p_expected_updated_at then
    raise exception 'QB_ORDER_EDIT_CONFLICT';
  end if;
  if v_order.status <> 'pendiente_preparacion'
    or exists (
      select 1
      from public.qb_order_preparations preparation
      where preparation.order_id = v_order.id
    )
    or exists (
      select 1
      from public.qb_order_delivery_items delivery
      where delivery.order_id = v_order.id
    )
    or exists (
      select 1
      from public.qb_receipt_orders receipt_order
      where receipt_order.order_id = v_order.id
    ) then
    raise exception 'QB_ORDER_EDIT_STARTED';
  end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    begin
      v_product_id := (v_item ->> 'product_id')::uuid;
      v_allowed_unit_id := (v_item ->> 'allowed_unit_id')::uuid;
      v_quantity := (v_item ->> 'quantity')::numeric;
    exception when others then
      raise exception 'Uno de los productos tiene datos invalidos.';
    end;

    if v_quantity is null or v_quantity <= 0 or v_quantity > 10000
      or abs(v_quantity * 1000 - round(v_quantity * 1000)) > 0.000001
      or length(trim(coalesce(v_item ->> 'notes', ''))) > 500 then
      raise exception 'Uno de los productos tiene cantidad o notas invalidas.';
    end if;
    if v_product_id = any(v_seen_products) then
      raise exception 'No repitas productos en el mismo pedido.';
    end if;
    v_seen_products := array_append(v_seen_products, v_product_id);

    select
      product.id,
      coalesce(product.controls_actual_weight, false) as controls_actual_weight,
      coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as base_unit_id
    into v_product
    from public.products product
    join public.qb_product_unit_settings settings
      on settings.product_id = product.id
    where product.id = v_product_id
      and product.is_active = true
      and coalesce(product.is_sellable, true) = true
      and coalesce(product.is_qb_loss_product, false) = false
      and settings.is_qb_active = true
      and settings.is_visible_in_qb_catalog = true;
    if not found then
      raise exception 'Uno de los productos ya no esta disponible.';
    end if;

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
      ) then
      raise exception 'La cantidad no coincide con la unidad seleccionada.';
    end if;

    select *
    into v_base_unit
    from public.qb_units unit
    where unit.id = v_product.base_unit_id
      and unit.is_active = true;
    if v_base_unit.id is null then
      raise exception 'La unidad base del producto no esta disponible.';
    end if;

    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      v_product.id,
      v_base_unit.id,
      v_product.controls_actual_weight,
      v_allowed.unit_id,
      v_allowed.presentation_id
    );
    if not coalesce(v_comp.is_valid, false) then
      raise exception '%', coalesce(v_comp.error_message, 'La unidad seleccionada ya no esta disponible.');
    end if;

    if v_allowed.unit_id is not null then
      select * into v_source_unit
      from public.qb_units unit
      where unit.id = v_allowed.unit_id and unit.is_active = true;
      if not found then
        raise exception 'La unidad seleccionada ya no esta disponible.';
      end if;
      v_factor := v_comp.conversion_factor;
      v_validated := v_validated || jsonb_build_array(
        jsonb_build_object(
          'product_id', v_product.id,
          'allowed_unit_id', v_allowed.id,
          'source_kind', 'universal_unit',
          'source_unit_id', v_source_unit.id,
          'source_label', v_source_unit.symbol,
          'requested_quantity', v_quantity,
          'base_unit_id', v_base_unit.id,
          'base_unit_symbol', v_base_unit.symbol,
          'physical_measurement_required', v_comp.physical_measurement_required,
          'base_quantity', case when v_comp.physical_measurement_required then null else round(v_quantity * v_factor, 6) end,
          'factor', case when v_comp.physical_measurement_required then null else v_factor end,
          'notes', nullif(trim(coalesce(v_item ->> 'notes', '')), ''),
          'snapshot', jsonb_build_object('allowed_unit_id', v_allowed.id, 'unit_name', v_source_unit.name)
        )
      );
    else
      select * into v_presentation
      from public.qb_product_presentations presentation
      where presentation.id = v_allowed.presentation_id
        and presentation.product_id = v_product.id
        and presentation.is_active = true
        and presentation.allow_order = true;
      if not found then
        raise exception 'La presentacion seleccionada ya no esta disponible.';
      end if;
      v_factor := v_comp.conversion_factor;
      v_validated := v_validated || jsonb_build_array(
        jsonb_build_object(
          'product_id', v_product.id,
          'allowed_unit_id', v_allowed.id,
          'source_kind', 'product_presentation',
          'product_presentation_id', v_presentation.id,
          'source_label', v_presentation.symbol,
          'requested_quantity', v_quantity,
          'base_unit_id', v_base_unit.id,
          'base_unit_symbol', v_base_unit.symbol,
          'physical_measurement_required', false,
          'base_quantity', round(v_quantity * v_factor, 6),
          'factor', v_factor,
          'notes', nullif(trim(coalesce(v_item ->> 'notes', '')), ''),
          'snapshot', jsonb_build_object('allowed_unit_id', v_allowed.id, 'presentation_name', v_presentation.name)
        )
      );
    end if;
  end loop;

  select array_agg(item.conversion_snapshot_id)
  into v_old_snapshot_ids
  from public.qb_order_items item
  where item.order_id = v_order.id
    and item.conversion_snapshot_id is not null;

  delete from public.qb_order_items item
  where item.order_id = v_order.id;

  delete from public.qb_conversion_snapshots snapshot
  where snapshot.id = any(coalesce(v_old_snapshot_ids, array[]::uuid[]));

  v_sort_order := 0;
  for v_item in select value from jsonb_array_elements(v_validated)
  loop
    v_sort_order := v_sort_order + 1;
    insert into public.qb_order_items (
      order_id,
      product_id,
      allowed_unit_id,
      source_kind,
      source_unit_id,
      product_presentation_id,
      source_label,
      requested_quantity,
      base_unit_id,
      base_unit_symbol,
      base_quantity,
      conversion_factor_to_base,
      customer_notes,
      sort_order,
      physical_measurement_required
    )
    values (
      v_order.id,
      (v_item ->> 'product_id')::uuid,
      (v_item ->> 'allowed_unit_id')::uuid,
      v_item ->> 'source_kind',
      nullif(v_item ->> 'source_unit_id', '')::uuid,
      nullif(v_item ->> 'product_presentation_id', '')::uuid,
      v_item ->> 'source_label',
      (v_item ->> 'requested_quantity')::numeric,
      (v_item ->> 'base_unit_id')::uuid,
      v_item ->> 'base_unit_symbol',
      nullif(v_item ->> 'base_quantity', '')::numeric,
      nullif(v_item ->> 'factor', '')::numeric,
      nullif(v_item ->> 'notes', ''),
      v_sort_order,
      coalesce((v_item ->> 'physical_measurement_required')::boolean, false)
    )
    returning id into v_item_id;

    if not coalesce((v_item ->> 'physical_measurement_required')::boolean, false) then
      insert into public.qb_conversion_snapshots (
        source_table,
        source_id,
        product_id,
        dimension_code,
        source_kind,
        source_unit_id,
        product_presentation_id,
        source_label,
        source_quantity,
        base_unit_id,
        base_unit_symbol,
        base_quantity,
        conversion_factor_to_base,
        snapshot,
        created_by
      )
      values (
        'qb_order_items',
        v_item_id,
        (v_item ->> 'product_id')::uuid,
        'pedido',
        v_item ->> 'source_kind',
        nullif(v_item ->> 'source_unit_id', '')::uuid,
        nullif(v_item ->> 'product_presentation_id', '')::uuid,
        v_item ->> 'source_label',
        (v_item ->> 'requested_quantity')::numeric,
        (v_item ->> 'base_unit_id')::uuid,
        v_item ->> 'base_unit_symbol',
        (v_item ->> 'base_quantity')::numeric,
        (v_item ->> 'factor')::numeric,
        v_item -> 'snapshot',
        v_user_id
      )
      returning id into v_snapshot_id;

      update public.qb_order_items
      set conversion_snapshot_id = v_snapshot_id
      where id = v_item_id;
    end if;
  end loop;

  if v_order.operational_date is distinct from p_operational_date then
    perform pg_advisory_xact_lock(
      hashtextextended(
        'qb-operational-day:' || p_operational_date::text,
        0
      )
    );
    select coalesce(max(day_order.position), 0) + 1
    into v_position
    from public.qb_operational_day_orders day_order
    where day_order.operational_date = p_operational_date;

    update public.qb_operational_day_orders day_order
    set operational_date = p_operational_date,
        position = v_position,
        row_version = row_version + 1,
        updated_at = now()
    where day_order.order_id = v_order.id;
  end if;

  update public.qb_orders orders
  set operational_date = p_operational_date,
      customer_notes = nullif(trim(coalesce(p_customer_notes, '')), ''),
      updated_at = now()
  where orders.id = v_order.id
  returning orders.updated_at into v_updated_at;

  insert into public.audit_logs (
    user_id,
    action,
    entity_type,
    entity_id,
    metadata
  )
  values (
    v_user_id,
    'admin_update_qb_internal_order',
    'qb_order',
    v_order.id,
    jsonb_build_object(
      'reference', v_order.public_reference,
      'previous_operational_date', v_order.operational_date,
      'operational_date', p_operational_date,
      'item_count', jsonb_array_length(v_validated)
    )
  );

  return jsonb_build_object(
    'id', v_order.id,
    'updated_at', v_updated_at,
    'item_count', jsonb_array_length(v_validated)
  );
end;
$$;

create or replace function public.admin_update_qb_internal_order_after_preparation(
  p_order_id uuid,
  p_expected_updated_at timestamp with time zone,
  p_operational_date date,
  p_customer_notes text,
  p_reason text,
  p_items jsonb,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_order public.qb_orders%rowtype;
  v_preparation public.qb_order_preparations%rowtype;
  v_saved public.qb_started_order_edit_requests%rowtype;
  v_input jsonb;
  v_current public.qb_order_items%rowtype;
  v_prep public.qb_order_preparation_items%rowtype;
  v_delivery public.qb_order_delivery_items%rowtype;
  v_product record;
  v_allowed public.qb_product_allowed_units%rowtype;
  v_source_unit public.qb_units%rowtype;
  v_base_unit public.qb_units%rowtype;
  v_presentation public.qb_product_presentations%rowtype;
  v_comp record;
  v_line_id uuid;
  v_product_id uuid;
  v_allowed_id uuid;
  v_quantity numeric(18,6);
  v_factor numeric(18,9);
  v_base_quantity numeric(18,6);
  v_pmr boolean;
  v_source_kind text;
  v_source_unit_id uuid;
  v_presentation_id uuid;
  v_source_label text;
  v_snapshot_id uuid;
  v_seen_products uuid[] := '{}';
  v_seen_items uuid[] := '{}';
  v_before jsonb;
  v_after jsonb;
  v_count integer := 0;
  v_updated_at timestamptz;
  v_request jsonb;
  v_response jsonb;
  v_current_date date := (now() at time zone 'America/La_Paz')::date;
begin
  select profile.role into v_role
  from public.profiles profile
  where profile.id = v_user_id and profile.is_active = true;
  if v_user_id is null or not coalesce(v_role in ('admin','administrador'), false) then
    raise exception 'Solo administracion puede modificar pedidos.';
  end if;
  if p_idempotency_key is null or length(trim(p_idempotency_key)) not between 8 and 200 then
    raise exception 'Clave de idempotencia invalida.';
  end if;
  if p_reason is null or length(trim(p_reason)) not between 3 and 500 then
    raise exception 'Indica un motivo de 3 a 500 caracteres.';
  end if;
  if p_customer_notes is not null and length(trim(p_customer_notes)) > 1000 then
    raise exception 'Las notas generales superan el limite permitido.';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
    or jsonb_array_length(p_items) not between 1 and 100 then
    raise exception 'El pedido debe conservar entre 1 y 100 productos.';
  end if;

  v_request := jsonb_build_object(
    'order_id',p_order_id,
    'expected_updated_at',p_expected_updated_at,'operational_date',p_operational_date,
    'customer_notes',nullif(trim(coalesce(p_customer_notes,'')),''),
    'reason',trim(p_reason),'items',p_items
  );
  insert into public.qb_started_order_edit_requests(idempotency_key,actor_id,request_payload)
  values(trim(p_idempotency_key),v_user_id,v_request) on conflict do nothing;
  select * into v_saved from public.qb_started_order_edit_requests
  where idempotency_key=trim(p_idempotency_key) for update;
  if v_saved.actor_id <> v_user_id or (
    v_saved.request_payload is distinct from v_request
    and not (
      not (v_saved.request_payload ? 'operational_date')
      and v_saved.request_payload = v_request - 'operational_date'
      and exists (select 1 from public.qb_orders o
        where o.id=p_order_id and o.operational_date=p_operational_date)
    )
  ) then
    raise exception 'QB_ORDER_EDIT_IDEMPOTENCY_CONFLICT';
  end if;
  if v_saved.response_payload is not null then
    return v_saved.response_payload || jsonb_build_object('replayed',true);
  end if;

  select * into v_order from public.qb_orders where id=p_order_id for update;
  if v_order.id is null then raise exception 'Pedido no encontrado.'; end if;
  if v_order.updated_at is distinct from p_expected_updated_at then
    raise exception 'QB_ORDER_EDIT_CONFLICT';
  end if;
  if v_order.delivered_at is not null or v_order.status in (
    'entregado_pendiente_recibo','incluido_en_recibo_borrador','recibo_emitido','cancelado'
  ) then
    raise exception 'QB_ORDER_ALREADY_DELIVERED';
  end if;
  if v_order.operational_date < v_current_date then
    raise exception 'No se puede modificar un pedido con fecha operativa pasada.';
  end if;
  if p_operational_date is distinct from v_order.operational_date then
    raise exception 'QB_ORDER_DATE_LOCKED_AFTER_PREPARATION';
  end if;
  select * into v_preparation from public.qb_order_preparations
  where order_id=p_order_id order by created_at desc limit 1 for update;
  if v_preparation.id is null or v_preparation.status='cancelado' then
    raise exception 'QB_ORDER_PREPARATION_NOT_ACTIVE';
  end if;

  -- First pass: validate every requested line before mutating
  for v_input in select value from jsonb_array_elements(p_items) loop
    begin
      v_line_id := nullif(v_input->>'order_item_id','')::uuid;
      v_product_id := (v_input->>'product_id')::uuid;
      v_allowed_id := (v_input->>'allowed_unit_id')::uuid;
      v_quantity := (v_input->>'quantity')::numeric;
    exception when others then
      raise exception 'Una linea tiene identificadores o cantidades invalidos.';
    end;
    if v_quantity is null or v_quantity <= 0 or v_quantity > 10000
      or abs(v_quantity*1000-round(v_quantity*1000)) > 0.000001
      or length(trim(coalesce(v_input->>'notes',''))) > 500 then
      raise exception 'Una linea tiene cantidad o notas invalidas.';
    end if;
    if v_product_id=any(v_seen_products) then raise exception 'No repitas productos en el pedido.'; end if;
    v_seen_products := array_append(v_seen_products,v_product_id);
    if v_line_id is not null then
      if v_line_id=any(v_seen_items) then raise exception 'Una linea se repite en el pedido.'; end if;
      v_seen_items := array_append(v_seen_items,v_line_id);
      select * into v_current from public.qb_order_items
      where id=v_line_id and order_id=p_order_id for update;
      if v_current.id is null then raise exception 'QB_ORDER_EDIT_CONFLICT'; end if;
      if v_current.row_version <> coalesce((v_input->>'expected_version')::integer,-1) then
        raise exception 'QB_ORDER_EDIT_CONFLICT';
      end if;
    else
      v_current := null;
    end if;

    select
      product.*,
      coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as resolved_base_unit_id
    into v_product
    from public.products product
    join public.qb_product_unit_settings settings on settings.product_id=product.id
    where product.id=v_product_id and product.is_active=true and coalesce(product.is_sellable,true)
      and not coalesce(product.is_qb_loss_product,false)
      and settings.is_qb_active and settings.is_visible_in_qb_catalog
    for share of product,settings;
    if v_product.id is null then raise exception 'Uno de los productos ya no esta disponible.'; end if;
    select * into v_allowed from public.qb_product_allowed_units unit
    where unit.id=v_allowed_id and unit.product_id=v_product_id and unit.usage_context='pedido'
      and unit.is_active for share;
    if v_allowed.id is null or (coalesce(v_allowed.min_quantity,0)>0 and v_quantity<v_allowed.min_quantity)
      or (coalesce(v_allowed.quantity_step,0)>0 and abs(
        ((v_quantity-coalesce(v_allowed.min_quantity,v_allowed.quantity_step))/v_allowed.quantity_step)
        - round((v_quantity-coalesce(v_allowed.min_quantity,v_allowed.quantity_step))/v_allowed.quantity_step)
      )>0.000001) then
      raise exception 'La cantidad no coincide con la unidad seleccionada.';
    end if;
    select * into v_base_unit from public.qb_units where id=v_product.resolved_base_unit_id and is_active for share;
    if v_base_unit.id is null then raise exception 'El producto no tiene unidad base activa.'; end if;

    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      v_product.id,
      v_base_unit.id,
      coalesce(v_product.controls_actual_weight, false),
      v_allowed.unit_id,
      v_allowed.presentation_id
    );
    if not coalesce(v_comp.is_valid, false) then
      raise exception '%', coalesce(v_comp.error_message, 'La unidad seleccionada no tiene dimension compatible.');
    end if;

    if v_line_id is not null and exists (
      select 1 from public.qb_order_delivery_items delivery
      where delivery.order_item_id=v_line_id and delivery.delivered_base_quantity>0
    ) and (v_current.product_id<>v_product_id or v_current.allowed_unit_id<>v_allowed_id
      or v_current.requested_quantity<>v_quantity) then
      raise exception 'QB_ORDER_LINE_ALREADY_DELIVERED';
    end if;
  end loop;

  -- Remove omitted, not-yet-delivered lines
  for v_current in select * from public.qb_order_items where order_id=p_order_id order by id for update loop
    if not (v_current.id=any(v_seen_items)) then
      if exists(select 1 from public.qb_order_delivery_items d where d.order_item_id=v_current.id and d.delivered_base_quantity>0)
        or exists(select 1 from public.qb_receipt_lines r where r.order_id=p_order_id and r.preparation_item_id in
          (select p.id from public.qb_order_preparation_items p where p.order_item_id=v_current.id)) then
        raise exception 'QB_ORDER_LINE_ALREADY_DELIVERED';
      end if;
      select * into v_prep from public.qb_order_preparation_items where order_item_id=v_current.id for update;
      select * into v_delivery from public.qb_order_delivery_items where order_item_id=v_current.id for update;
      if v_delivery.id is not null and (
        v_delivery.delivered_base_quantity>0
        or exists(select 1 from public.qb_order_delivery_movements m where m.delivery_item_id=v_delivery.id)
        or exists(select 1 from public.qb_same_day_reconciliation_requests r where r.delivery_item_id=v_delivery.id)
      ) then raise exception 'QB_ORDER_LINE_ALREADY_DELIVERED'; end if;
      v_before := jsonb_build_object('order_item',to_jsonb(v_current),
        'preparation_item',case when v_prep.id is null then null else to_jsonb(v_prep) end,
        'delivery_item',case when v_delivery.id is null then null else to_jsonb(v_delivery) end);
      insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
      values(v_user_id,'admin_remove_qb_order_line','qb_order_item',v_current.id,
        jsonb_build_object('reason',trim(p_reason),'before',v_before,'order_id',p_order_id));
      if v_delivery.id is not null then delete from public.qb_order_delivery_items where id=v_delivery.id; end if;
      if v_prep.id is not null then delete from public.qb_order_preparation_items where id=v_prep.id; end if;
      delete from public.qb_order_items where id=v_current.id;
      v_count := v_count+1;
    end if;
  end loop;

  -- Apply retained and newly added lines
  for v_input in select value from jsonb_array_elements(p_items) loop
    v_line_id := nullif(v_input->>'order_item_id','')::uuid;
    v_product_id := (v_input->>'product_id')::uuid;
    v_allowed_id := (v_input->>'allowed_unit_id')::uuid;
    v_quantity := (v_input->>'quantity')::numeric;
    select
      product.*,
      coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id) as resolved_base_unit_id
    into v_product
    from public.products product
    join public.qb_product_unit_settings settings on settings.product_id=product.id
    where product.id=v_product_id;
    select * into v_base_unit from public.qb_units where id=v_product.resolved_base_unit_id;
    select * into v_allowed from public.qb_product_allowed_units where id=v_allowed_id;
    select * into v_comp
    from private.resolve_qb_unit_compatibility(
      v_product.id,
      v_base_unit.id,
      coalesce(v_product.controls_actual_weight, false),
      v_allowed.unit_id,
      v_allowed.presentation_id
    );
    v_pmr := coalesce(v_comp.physical_measurement_required, false);
    if v_allowed.unit_id is not null then
      select * into v_source_unit from public.qb_units where id=v_allowed.unit_id;
      v_source_kind:='universal_unit'; v_source_label:=v_source_unit.symbol; v_source_unit_id:=v_source_unit.id;
      v_presentation_id:=null;
    else
      select * into v_presentation from public.qb_product_presentations where id=v_allowed.presentation_id;
      v_source_kind:='product_presentation'; v_source_label:=v_presentation.symbol; v_presentation_id:=v_presentation.id;
      v_source_unit_id:=null;
    end if;
    v_factor := case when v_pmr then null else v_comp.conversion_factor end;
    v_base_quantity := case when v_pmr then null else round(v_quantity * v_factor, 6) end;

    if v_line_id is null then
      insert into public.qb_order_items(order_id,product_id,allowed_unit_id,source_kind,source_unit_id,
        product_presentation_id,source_label,requested_quantity,base_unit_id,base_unit_symbol,base_quantity,
        conversion_factor_to_base,customer_notes,sort_order,physical_measurement_required)
      values(p_order_id,v_product_id,v_allowed_id,v_source_kind,v_source_unit_id,v_presentation_id,v_source_label,
        v_quantity,v_base_unit.id,v_base_unit.symbol,v_base_quantity,v_factor,
        nullif(trim(coalesce(v_input->>'notes','')),''),coalesce((select max(sort_order)+1 from public.qb_order_items where order_id=p_order_id),1),
        v_pmr)
      returning id into v_line_id;
      if not v_pmr then
        insert into public.qb_conversion_snapshots(source_table,source_id,product_id,dimension_code,source_kind,
          source_unit_id,product_presentation_id,source_label,source_quantity,base_unit_id,base_unit_symbol,
          base_quantity,conversion_factor_to_base,snapshot,created_by)
        values('qb_order_items',v_line_id,v_product_id,'pedido',v_source_kind,v_source_unit_id,v_presentation_id,
          v_source_label,v_quantity,v_base_unit.id,v_base_unit.symbol,v_base_quantity,v_factor,
          jsonb_build_object('allowed_unit_id',v_allowed_id,'source_label',v_source_label,'reason',trim(p_reason)),v_user_id)
        returning id into v_snapshot_id;
        update public.qb_order_items set conversion_snapshot_id=v_snapshot_id where id=v_line_id;
      end if;
      insert into public.qb_order_preparation_items(preparation_id,order_item_id,product_id,requested_source_label,
        requested_quantity,requested_base_unit_id,requested_base_unit_symbol,requested_base_quantity,actual_quantity,
        actual_base_quantity,status,preparation_check,display_unit_id,physical_measurement_required)
      values(v_preparation.id,v_line_id,v_product_id,v_source_label,v_quantity,v_base_unit.id,v_base_unit.symbol,
        v_base_quantity,0,case when v_pmr then null else 0 end,'no_disponible',false,'original',v_pmr);
      insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
      values(v_user_id,'admin_add_qb_order_line','qb_order_item',v_line_id,
        jsonb_build_object('reason',trim(p_reason),'after',jsonb_build_object('product_id',v_product_id,
        'quantity',v_quantity,'unit',v_source_label,'base_quantity',v_base_quantity,'physical_measurement_required',v_pmr),'order_id',p_order_id));
      v_count:=v_count+1;
    else
      select * into v_current from public.qb_order_items where id=v_line_id and order_id=p_order_id for update;
      select * into v_prep from public.qb_order_preparation_items where order_item_id=v_line_id for update;
      select * into v_delivery from public.qb_order_delivery_items where order_item_id=v_line_id for update;
      v_before:=jsonb_build_object('order_item',to_jsonb(v_current),
        'preparation_item',case when v_prep.id is null then null else to_jsonb(v_prep) end,
        'delivery_item',case when v_delivery.id is null then null else to_jsonb(v_delivery) end);
      if v_current.product_id<>v_product_id or v_current.allowed_unit_id<>v_allowed_id or v_current.requested_quantity<>v_quantity then
        if exists(select 1 from public.qb_order_delivery_items d where d.order_item_id=v_line_id and d.delivered_base_quantity>0)
          or exists(select 1 from public.qb_order_delivery_movements m where m.delivery_item_id=v_delivery.id)
          or exists(select 1 from public.qb_same_day_reconciliation_requests r where r.delivery_item_id=v_delivery.id)
          or exists(select 1 from public.qb_receipt_lines r where r.order_id=p_order_id and r.preparation_item_id=v_prep.id) then
          raise exception 'QB_ORDER_LINE_ALREADY_DELIVERED';
        end if;
        v_snapshot_id := null;
        if not v_pmr then
          insert into public.qb_conversion_snapshots(source_table,source_id,product_id,dimension_code,source_kind,
            source_unit_id,product_presentation_id,source_label,source_quantity,base_unit_id,base_unit_symbol,
            base_quantity,conversion_factor_to_base,snapshot,created_by)
          values('qb_order_items',v_line_id,v_product_id,'pedido',v_source_kind,v_source_unit_id,v_presentation_id,
            v_source_label,v_quantity,v_base_unit.id,v_base_unit.symbol,v_base_quantity,
            v_factor,jsonb_build_object('allowed_unit_id',v_allowed_id,'reason',trim(p_reason)),v_user_id)
          returning id into v_snapshot_id;
        end if;
        update public.qb_order_items set product_id=v_product_id,allowed_unit_id=v_allowed_id,source_kind=v_source_kind,
          source_unit_id=v_source_unit_id,product_presentation_id=v_presentation_id,source_label=v_source_label,
          requested_quantity=v_quantity,base_unit_id=v_base_unit.id,base_unit_symbol=v_base_unit.symbol,
          base_quantity=v_base_quantity,conversion_factor_to_base=v_factor,conversion_snapshot_id=v_snapshot_id,
          physical_measurement_required=v_pmr,
          customer_notes=nullif(trim(coalesce(v_input->>'notes','')),''),row_version=row_version+1,updated_at=now()
        where id=v_line_id;
        if v_prep.id is not null then
          update public.qb_order_preparation_items set
            product_id=v_product_id,
            requested_source_label=v_source_label,
            requested_quantity=v_quantity,
            requested_base_unit_id=v_base_unit.id,
            requested_base_unit_symbol=v_base_unit.symbol,
            requested_base_quantity=v_base_quantity,
            physical_measurement_required=v_pmr,
            actual_quantity=0,
            actual_base_quantity=case when v_pmr then null else 0 end,
            actual_allowed_unit_id=null,
            actual_source_kind=null,
            actual_source_unit_id=null,
            actual_product_presentation_id=null,
            actual_source_label=null,
            actual_base_unit_id=null,
            actual_base_unit_symbol=null,
            conversion_factor_to_base=null,
            conversion_snapshot_id=null,
            actual_weight_kg=case when v_pmr then null else actual_weight_kg end,
            actual_weight_value=case when v_pmr then null else actual_weight_value end,
            actual_weight_unit_id=case when v_pmr then null else actual_weight_unit_id end,
            actual_weight_factor_to_kg=case when v_pmr then null else actual_weight_factor_to_kg end,
            preparation_check=false,
            status='no_disponible',
            origin_plan_confirmed=false,
            planned_pending_base_quantity=0,
            planned_external_base_quantity=0,
            planned_review_base_quantity=0,
            row_version=row_version+1,
            updated_at=now()
          where id=v_prep.id;
        end if;
        if v_delivery.id is not null then
          update public.qb_order_delivery_items set
            product_id=v_product_id,source_label=v_source_label,base_unit_id=v_base_unit.id,
            base_unit_symbol=v_base_unit.symbol,conversion_factor_to_base=v_factor,
            physical_measurement_required=v_pmr,
            prepared_quantity_snapshot=0,
            prepared_base_quantity_snapshot=0,
            externally_sourced_quantity=0,externally_sourced_base_quantity=0,
            delivered_quantity=0,delivered_base_quantity=0,delivery_check=false,
            source_origin_confirmed=false,warehouse_used_base_quantity=0,
            pending_incoming_base_quantity=0,external_definitive_base_quantity=0,
            origin_review_base_quantity=0,row_version=row_version+1,
            last_idempotency_key=null,updated_at=now()
          where id=v_delivery.id;
        end if;
        v_after:=jsonb_build_object('order_item',to_jsonb((select i from public.qb_order_items i where i.id=v_line_id)),
          'preparation_item',case when v_prep.id is null then null else to_jsonb((select p from public.qb_order_preparation_items p where p.id=v_prep.id)) end,
          'delivery_item',case when v_delivery.id is null then null else to_jsonb((select d from public.qb_order_delivery_items d where d.id=v_delivery.id)) end);
        insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
        values(v_user_id,'admin_update_qb_order_line_after_preparation','qb_order_item',v_line_id,
          jsonb_build_object('reason',trim(p_reason),'before',v_before,'after',v_after,'order_id',p_order_id,
          'physical_measurement_preserved',v_prep.id is not null));
        v_count:=v_count+1;
      elsif v_current.customer_notes is distinct from nullif(trim(coalesce(v_input->>'notes','')),'') then
        update public.qb_order_items set customer_notes=nullif(trim(coalesce(v_input->>'notes','')),''),
          row_version=row_version+1,updated_at=now() where id=v_line_id;
        insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
        values(v_user_id,'admin_update_qb_order_line_note','qb_order_item',v_line_id,
          jsonb_build_object('reason',trim(p_reason),'before',v_current.customer_notes,
          'after',nullif(trim(coalesce(v_input->>'notes','')),''),'order_id',p_order_id));
        v_count:=v_count+1;
      end if;
    end if;
  end loop;

  update public.qb_orders set customer_notes=nullif(trim(coalesce(p_customer_notes,'')),''),updated_at=now()
  where id=p_order_id returning updated_at into v_updated_at;
  insert into public.audit_logs(user_id,action,entity_type,entity_id,metadata)
  values(v_user_id,'admin_update_qb_order_after_preparation','qb_order',p_order_id,
    jsonb_build_object('reason',trim(p_reason),'before',jsonb_build_object('customer_notes',v_order.customer_notes),
      'after',jsonb_build_object('customer_notes',nullif(trim(coalesce(p_customer_notes,'')),'')),
      'line_changes',v_count,'preparation_id',v_preparation.id));
  v_response:=jsonb_build_object('id',p_order_id,'updated_at',v_updated_at,'changed_lines',v_count,'replayed',false);
  update public.qb_started_order_edit_requests set response_payload=v_response
  where idempotency_key=trim(p_idempotency_key);
  return v_response;
end;
$$;

create or replace function public.admin_update_qb_requested_quantity(
  p_order_item_id uuid,
  p_expected_version integer,
  p_requested_quantity numeric,
  p_reason text,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_order public.qb_orders%rowtype;
  v_item public.qb_order_items%rowtype;
  v_order_updated_at timestamptz;
  v_has_downstream boolean;
begin
  select role into v_role from public.profiles where id = v_user_id and is_active = true;
  if v_user_id is null or not coalesce(v_role in ('admin', 'administrador'), false) then
    raise exception 'Solo administracion puede corregir lo solicitado.';
  end if;
  if p_requested_quantity is null or p_requested_quantity <= 0
    or length(trim(coalesce(p_reason, ''))) < 3 then raise exception 'Correccion invalida.'; end if;
  select * into v_item from public.qb_order_items where id = p_order_item_id for update;
  if v_item.id is null or v_item.row_version <> p_expected_version then
    raise exception 'QB_MATRIX_CONFLICT: la solicitud cambio en otro dispositivo.' using errcode = '40001';
  end if;
  select * into v_order from public.qb_orders where id = v_item.order_id for update;
  if v_item.order_input_mode <> 'quantity' then
    raise exception 'Las lineas por monto no admiten correccion de cantidad en la matriz.';
  end if;
  if exists (
    select 1 from public.qb_receipt_orders receipt_order
    join public.qb_receipts receipt on receipt.id = receipt_order.receipt_id
    where receipt_order.order_id = v_order.id and receipt.status <> 'borrador'
  ) then raise exception 'El pedido ya pertenece a un recibo emitido.'; end if;
  select exists (
    select 1 from public.qb_order_preparation_items where order_item_id = v_item.id
    union all
    select 1 from public.qb_order_delivery_items where order_item_id = v_item.id
  ) into v_has_downstream;
  if exists (
    select 1 from public.qb_order_line_change_events event
    where event.order_item_id = p_order_item_id and event.stage = 'solicitud'
      and event.field_name = 'requested_quantity' and event.idempotency_key = p_idempotency_key
  ) then
    return jsonb_build_object('id', v_item.id, 'row_version', v_item.row_version, 'replayed', true);
  end if;
  insert into public.qb_order_line_change_events (
    order_id, order_item_id, customer_account_id, stage, field_name, old_value, new_value,
    unit_label, actor_id, actor_role, reason, correlation_key, idempotency_key
  ) values (
    v_order.id, v_item.id, v_order.customer_account_id, 'solicitud', 'requested_quantity',
    to_jsonb(v_item.requested_quantity), to_jsonb(p_requested_quantity), v_item.source_label,
    v_user_id, v_role, trim(p_reason), p_idempotency_key, p_idempotency_key
  );
  update public.qb_order_items
  set requested_quantity = p_requested_quantity,
      base_quantity = case when physical_measurement_required then null else round(p_requested_quantity * conversion_factor_to_base, 6) end,
      row_version = row_version + 1
  where id = v_item.id returning * into v_item;

  update public.qb_order_preparation_items
  set requested_quantity = v_item.requested_quantity,
      requested_base_quantity = v_item.base_quantity,
      status = case
        when actual_quantity = 0 then 'no_disponible'
        when abs(actual_quantity - v_item.requested_quantity) <= 0.000001 then 'completo'
        else 'parcial'
      end
  where order_item_id = v_item.id;

  update public.qb_orders set updated_at = now() where id = v_order.id
  returning updated_at into v_order_updated_at;
  return jsonb_build_object(
    'id', v_item.id,
    'row_version', v_item.row_version,
    'order_updated_at', v_order_updated_at,
    'warning', case when v_has_downstream
      then 'Ya existe preparacion o entrega; revisa las diferencias.'
      else null end
  );
end;
$$;

-- ============================================================================
-- 6. Fix Preparation & Delivery RPCs, Checks, Weight Inheritance & Triggers
-- ============================================================================
create or replace function public.save_qb_matrix_preparation_item(
  p_order_item_id uuid,
  p_expected_version integer,
  p_prepared_quantity numeric,
  p_preparation_check boolean,
  p_note text,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_order public.qb_orders%rowtype;
  v_order_item public.qb_order_items%rowtype;
  v_preparation public.qb_order_preparations%rowtype;
  v_item public.qb_order_preparation_items%rowtype;
  v_base numeric(18,6);
  v_base_kg_factor numeric;
  v_status text;
  v_order_updated_at timestamptz;
begin
  select role into v_role from public.profiles where id = v_user_id and is_active = true;
  if v_user_id is null or not coalesce(v_role in ('admin', 'administrador', 'inventario', 'supervisor'), false) then
    raise exception 'No tienes permisos para preparar pedidos.';
  end if;
  if p_prepared_quantity is null or p_prepared_quantity not between 0 and 999999999
    or length(trim(coalesce(p_idempotency_key, ''))) < 8
    or length(coalesce(p_note, '')) > 500 then
    raise exception 'Datos de preparacion invalidos.';
  end if;

  select * into v_order_item from public.qb_order_items
  where id = p_order_item_id for update;
  if v_order_item.id is null then raise exception 'Linea de pedido no encontrada.'; end if;
  select * into v_order from public.qb_orders where id = v_order_item.order_id for update;
  if v_order.status in ('cancelado', 'entregado_pendiente_recibo', 'recibo_emitido') then
    raise exception 'El pedido ya no admite preparacion.';
  end if;
  select * into v_preparation from public.qb_order_preparations
  where order_id = v_order.id for update;
  if v_preparation.id is null then
    insert into public.qb_order_preparations (order_id, status, started_by)
    values (v_order.id, 'en_preparacion', v_user_id)
    returning * into v_preparation;
  elsif v_preparation.status <> 'en_preparacion' then
    raise exception 'La preparacion no esta abierta.';
  end if;

  select * into v_item from public.qb_order_preparation_items
  where order_item_id = p_order_item_id for update;
  if v_item.id is null then
    insert into public.qb_order_preparation_items (
      preparation_id, order_item_id, product_id, requested_source_label,
      requested_quantity, requested_base_unit_id, requested_base_unit_symbol,
      requested_base_quantity, actual_base_quantity, status, physical_measurement_required
    ) values (
      v_preparation.id, v_order_item.id, v_order_item.product_id, v_order_item.source_label,
      v_order_item.requested_quantity, v_order_item.base_unit_id, v_order_item.base_unit_symbol,
      v_order_item.base_quantity,
      case when v_order_item.physical_measurement_required then null else 0 end,
      'no_disponible',
      v_order_item.physical_measurement_required
    ) returning * into v_item;
  end if;
  if v_item.last_idempotency_key = p_idempotency_key then
    return jsonb_build_object('id', v_item.id, 'row_version', v_item.row_version, 'replayed', true);
  end if;
  if v_item.row_version <> p_expected_version then
    raise exception 'QB_MATRIX_CONFLICT: la preparacion cambio en otro dispositivo.'
      using errcode = '40001';
  end if;

  if v_order_item.physical_measurement_required then
    if p_prepared_quantity = 0 or v_item.actual_weight_kg is null or v_item.actual_weight_kg <= 0 then
      v_base := null;
    else
      select private.qb_weight_unit_kg_factor(u.code, u.name, u.symbol)
      into v_base_kg_factor
      from public.qb_units u
      where u.id = v_order_item.base_unit_id and u.is_active;
      v_base := round(v_item.actual_weight_kg / coalesce(v_base_kg_factor, 1), 6);
    end if;
  else
    v_base := round(p_prepared_quantity * v_order_item.conversion_factor_to_base, 6);
  end if;

  v_status := case
    when p_prepared_quantity = 0 then 'no_disponible'
    when abs(p_prepared_quantity - v_order_item.requested_quantity) <= 0.000001 then 'completo'
    else 'parcial'
  end;

  insert into public.qb_order_line_change_events (
    order_id, order_item_id, customer_account_id, stage, field_name,
    old_value, new_value, unit_label, actor_id, actor_role, correlation_key, idempotency_key
  ) values
    (v_order.id, v_order_item.id, v_order.customer_account_id, 'preparacion', 'prepared_quantity',
      to_jsonb(v_item.actual_quantity), to_jsonb(p_prepared_quantity), v_order_item.source_label,
      v_user_id, v_role, p_idempotency_key, p_idempotency_key),
    (v_order.id, v_order_item.id, v_order.customer_account_id, 'preparacion', 'preparation_check',
      to_jsonb(v_item.preparation_check), to_jsonb(p_preparation_check), null,
      v_user_id, v_role, p_idempotency_key, p_idempotency_key),
    (v_order.id, v_order_item.id, v_order.customer_account_id, 'preparacion', 'preparation_note',
      to_jsonb(v_item.notes), to_jsonb(nullif(trim(coalesce(p_note, '')), '')), null,
      v_user_id, v_role, p_idempotency_key, p_idempotency_key)
  on conflict do nothing;

  update public.qb_order_preparation_items
  set status = v_status,
      actual_allowed_unit_id = case when p_prepared_quantity > 0 then v_order_item.allowed_unit_id else null end,
      actual_source_kind = case when p_prepared_quantity > 0 then v_order_item.source_kind else null end,
      actual_source_unit_id = case when p_prepared_quantity > 0 then v_order_item.source_unit_id else null end,
      actual_product_presentation_id = case when p_prepared_quantity > 0 then v_order_item.product_presentation_id else null end,
      actual_source_label = case when p_prepared_quantity > 0 then v_order_item.source_label else null end,
      actual_quantity = p_prepared_quantity,
      actual_base_unit_id = case when p_prepared_quantity > 0 then v_order_item.base_unit_id else null end,
      actual_base_unit_symbol = case when p_prepared_quantity > 0 then v_order_item.base_unit_symbol else null end,
      actual_base_quantity = v_base,
      actual_weight_kg = case when v_order_item.physical_measurement_required and p_prepared_quantity > 0 and v_base is null then null else actual_weight_kg end,
      conversion_factor_to_base = case when p_prepared_quantity > 0 and not v_order_item.physical_measurement_required then v_order_item.conversion_factor_to_base else null end,
      conversion_snapshot_id = case when p_prepared_quantity > 0 and not v_order_item.physical_measurement_required then v_order_item.conversion_snapshot_id else null end,
      preparation_check = p_preparation_check,
      notes = nullif(trim(coalesce(p_note, '')), ''),
      prepared_by_line = v_user_id,
      prepared_at_line = now(),
      row_version = row_version + 1,
      last_idempotency_key = p_idempotency_key
  where id = v_item.id
  returning * into v_item;

  update public.qb_orders set status = 'en_preparacion' where id = v_order.id
  returning updated_at into v_order_updated_at;
  return jsonb_build_object(
    'id', v_item.id,
    'row_version', v_item.row_version,
    'status', v_item.status,
    'order_updated_at', v_order_updated_at
  );
end;
$$;

create or replace function public.save_qb_matrix_preparation_item_with_weight(
  p_order_item_id uuid,
  p_expected_version integer,
  p_prepared_quantity numeric,
  p_preparation_check boolean,
  p_actual_weight_kg numeric,
  p_note text,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_result jsonb;
  v_user_id uuid := auth.uid();
  v_role text;
  v_order_item public.qb_order_items%rowtype;
  v_order public.qb_orders%rowtype;
  v_item public.qb_order_preparation_items%rowtype;
  v_old_weight numeric(18, 6);
  v_base_kg_factor numeric;
  v_effective_weight numeric(18, 6) := p_actual_weight_kg;
begin
  if p_actual_weight_kg is not null and p_actual_weight_kg < 0 then
    raise exception 'El peso real no puede ser negativo.';
  end if;

  select * into v_order_item from public.qb_order_items where id = p_order_item_id;
  if v_order_item.physical_measurement_required and v_effective_weight is not null and v_effective_weight = 0 then
    raise exception 'El peso físico real debe ser mayor a cero.';
  end if;

  v_result := public.save_qb_matrix_preparation_item(
    p_order_item_id,
    p_expected_version,
    p_prepared_quantity,
    p_preparation_check,
    p_note,
    p_idempotency_key
  );

  select *
  into v_item
  from public.qb_order_preparation_items
  where order_item_id = p_order_item_id
  for update;

  if coalesce((v_result ->> 'replayed')::boolean, false) then
    return v_result || jsonb_build_object(
      'actual_weight_kg',
      v_item.actual_weight_kg
    );
  end if;

  select *
  into v_order
  from public.qb_orders
  where id = v_order_item.order_id;

  select role
  into v_role
  from public.profiles
  where id = v_user_id;

  v_old_weight := v_item.actual_weight_kg;

  if v_order_item.physical_measurement_required then
    select private.qb_weight_unit_kg_factor(u.code, u.name, u.symbol)
    into v_base_kg_factor
    from public.qb_units u
    where u.id = v_order_item.base_unit_id and u.is_active;

    update public.qb_order_preparation_items
    set actual_weight_kg = v_effective_weight,
        actual_base_quantity = case
          when actual_quantity = 0 then null
          when v_effective_weight is not null and v_effective_weight > 0 then
            round(v_effective_weight / coalesce(v_base_kg_factor, 1), 6)
          else null
        end
    where id = v_item.id;
  else
    update public.qb_order_preparation_items
    set actual_weight_kg = v_effective_weight
    where id = v_item.id;
  end if;

  insert into public.qb_order_line_change_events (
    order_id,
    order_item_id,
    customer_account_id,
    stage,
    field_name,
    old_value,
    new_value,
    unit_label,
    actor_id,
    actor_role,
    correlation_key,
    idempotency_key
  )
  values (
    v_order.id,
    v_order_item.id,
    v_order.customer_account_id,
    'preparacion',
    'actual_weight_kg',
    to_jsonb(v_old_weight),
    to_jsonb(v_effective_weight),
    'kg',
    v_user_id,
    v_role,
    p_idempotency_key,
    p_idempotency_key
  )
  on conflict do nothing;

  return v_result || jsonb_build_object(
    'actual_weight_kg',
    v_effective_weight
  );
end;
$$;

create or replace function public.save_qb_matrix_preparation_origin_with_unit(
  p_order_item_id uuid,
  p_expected_version integer,
  p_prepared_quantity numeric,
  p_preparation_check boolean,
  p_actual_weight_kg numeric,
  p_display_unit_id text,
  p_note text,
  p_pending_base_quantity numeric,
  p_external_base_quantity numeric,
  p_review_base_quantity numeric,
  p_origin_plan_confirmed boolean,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_user uuid := auth.uid();
  v_role text;
  v_order_item public.qb_order_items%rowtype;
  v_prep_item public.qb_order_preparation_items%rowtype;
  v_old jsonb;
  v_new jsonb;
  v_result jsonb;
begin
  select role into v_role from public.profiles where id = v_user and is_active;
  if v_user is null or not coalesce(v_role in ('admin','administrador','inventario','supervisor'), false) then
    raise exception 'No tienes permiso para definir el origen durante la preparación.';
  end if;
  if p_pending_base_quantity < 0 or p_external_base_quantity < 0 or p_review_base_quantity < 0
    or p_pending_base_quantity is null or p_external_base_quantity is null or p_review_base_quantity is null then
    raise exception 'Las cantidades del origen no pueden ser negativas.';
  end if;

  select * into v_order_item from public.qb_order_items where id = p_order_item_id for update;
  if v_order_item.id is null then raise exception 'Línea de pedido no encontrada.'; end if;
  v_result := public.save_qb_matrix_preparation_item_with_unit(
    p_order_item_id,p_expected_version,p_prepared_quantity,p_preparation_check,
    p_actual_weight_kg,p_display_unit_id,p_note,p_idempotency_key
  );
  select * into v_prep_item from public.qb_order_preparation_items
    where order_item_id = p_order_item_id for update;
  if coalesce((v_result->>'replayed')::boolean,false) then return v_result; end if;

  if p_origin_plan_confirmed then
    if v_order_item.physical_measurement_required then
      if v_prep_item.actual_base_quantity is null then
        raise exception 'Registra el peso físico real antes de confirmar el reparto de origen.';
      end if;
    elsif abs(
      coalesce(v_prep_item.actual_base_quantity, 0) + p_pending_base_quantity + p_external_base_quantity
      + p_review_base_quantity - v_order_item.base_quantity
    ) > 0.00001 then
      raise exception 'El reparto del origen debe sumar exactamente lo solicitado: almacén, pendiente de ingreso hoy, externo definitivo y por verificar.';
    end if;
  end if;

  v_old := jsonb_build_object(
    'warehouse',v_prep_item.actual_base_quantity,
    'pending',v_prep_item.planned_pending_base_quantity,
    'external',v_prep_item.planned_external_base_quantity,
    'review',v_prep_item.planned_review_base_quantity,
    'confirmed',v_prep_item.origin_plan_confirmed
  );
  v_new := jsonb_build_object(
    'warehouse',v_prep_item.actual_base_quantity,
    'pending',p_pending_base_quantity,
    'external',p_external_base_quantity,
    'review',p_review_base_quantity,
    'confirmed',p_origin_plan_confirmed
  );
  update public.qb_order_preparation_items
    set planned_pending_base_quantity = p_pending_base_quantity,
        planned_external_base_quantity = p_external_base_quantity,
        planned_review_base_quantity = p_review_base_quantity,
        origin_plan_confirmed = p_origin_plan_confirmed
    where id = v_prep_item.id;
  insert into public.qb_order_line_change_events(
    order_id,order_item_id,customer_account_id,stage,field_name,old_value,new_value,
    unit_label,actor_id,actor_role,correlation_key,idempotency_key
  ) values (
    v_order_item.order_id,v_order_item.id,
    (select customer_account_id from public.qb_orders where id=v_order_item.order_id),
    'preparacion','merchandise_origin_plan',v_old,v_new,v_order_item.base_unit_symbol,
    v_user,v_role,p_idempotency_key,p_idempotency_key
  ) on conflict do nothing;
  return v_result || jsonb_build_object('origin_plan_confirmed',p_origin_plan_confirmed);
end;
$$;

create or replace function public.save_qb_matrix_delivery_item_with_weight_v2(
  p_order_item_id uuid,
  p_expected_version integer,
  p_externally_sourced_quantity numeric,
  p_delivered_quantity numeric,
  p_delivery_check boolean,
  p_actual_weight_kg numeric,
  p_note text,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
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
  join public.products product on product.id = item.product_id and product.controls_actual_weight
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
$$;

create or replace function public.save_qb_matrix_delivery_origin_with_weight_snapshot(
  p_order_item_id uuid,
  p_expected_version integer,
  p_externally_sourced_quantity numeric,
  p_delivered_quantity numeric,
  p_delivery_check boolean,
  p_actual_weight_value numeric,
  p_actual_weight_unit_id uuid,
  p_actual_weight_factor_to_kg numeric,
  p_clear_actual_weight boolean,
  p_display_unit_id text,
  p_note text,
  p_warehouse_base_quantity numeric,
  p_pending_base_quantity numeric,
  p_external_definitive_base_quantity numeric,
  p_review_base_quantity numeric,
  p_source_origin_confirmed boolean,
  p_idempotency_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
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
    if v_previous.id is not null then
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
$$;

create or replace function private.guard_qb_delivery_historical_equivalence()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
begin
  if new.status = 'confirmado' and exists (
    select 1
    from public.qb_order_items i
    join public.products p on p.id = i.product_id
    join public.qb_units b on b.id = i.base_unit_id
    join public.qb_unit_dimensions d on d.id = b.dimension_id
    left join lateral private.resolve_qb_unit_compatibility(
      i.product_id,
      i.base_unit_id,
      coalesce(p.controls_actual_weight, false),
      i.source_unit_id,
      i.product_presentation_id
    ) comp on true
    where i.order_id = new.order_id
      and d.code = 'legacy_dump'
      and not (
        (
          i.physical_measurement_required = true
          and coalesce(comp.is_valid, false) = true
          and comp.mode = 'deferred_weight'
        )
        or (
          i.physical_measurement_required = false
          and coalesce(comp.is_valid, false) = true
          and comp.mode = 'known_conversion'
          and comp.conversion_factor is not null
          and abs(coalesce(i.conversion_factor_to_base, 0) - comp.conversion_factor) <= 0.00001
          and abs(coalesce(i.base_quantity, 0) - round(i.requested_quantity * comp.conversion_factor, 6)) <= 0.0001
        )
      )
  ) then
    raise exception 'Revisar equivalencia histórica antes de confirmar la entrega.';
  end if;
  return new;
end;
$$;

-- ============================================================================
-- 7. Audited Administrative Review for Historical Order Equivalences (Case 4)
--    Supports both canonical fixed-weight repair (e.g. ARROBA -> 22.5 KG)
--    and deferred-weight container activation (e.g. CAJA -> peso real diferido)
--    while keeping base_unit_id aligned with the product's inventory unit.
-- ============================================================================
create or replace function public.review_qb_historical_order_equivalence(
  p_order_item_id uuid,
  p_expected_version integer,
  p_allowed_unit_id uuid,
  p_reason text,
  p_apply boolean,
  p_expected_factor numeric,
  p_expected_preparation_version integer,
  p_expected_delivery_version integer
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_order public.qb_orders%rowtype;
  v_item public.qb_order_items%rowtype;
  v_prep public.qb_order_preparation_items%rowtype;
  v_delivery public.qb_order_delivery_items%rowtype;
  v_product public.products%rowtype;
  v_base public.qb_units%rowtype;
  v_source public.qb_units%rowtype;
  v_allowed_row public.qb_product_allowed_units%rowtype;
  v_allowed uuid;
  v_comp record;
  v_factor numeric(18,9);
  v_base_kg_factor numeric;
  v_snapshot uuid;
  v_before jsonb;
  v_after jsonb;
begin
  if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador'), false) then
    raise exception 'QB_ORDER_ADMIN_REQUIRED' using errcode = '42501';
  end if;

  select o.* into v_order
  from public.qb_orders o
  join public.qb_order_items i on i.order_id = o.id
  where i.id = p_order_item_id
  for update of o;

  if not found or v_order.delivered_at is not null
    or v_order.status not in ('pendiente_preparacion','en_preparacion','preparado')
    or exists (select 1 from public.qb_order_delivery_confirmations where order_id = v_order.id and status = 'confirmado')
    or exists (select 1 from public.qb_receipt_lines where order_id = v_order.id)
    or exists (select 1 from public.qb_order_delivery_movements where order_id = v_order.id) then
    raise exception 'La revisión requiere un pedido abierto sin entregas confirmadas ni recibos.';
  end if;

  select * into strict v_item
  from public.qb_order_items
  where id = p_order_item_id
  for update;

  if v_item.row_version is distinct from p_expected_version
    or v_item.order_input_mode <> 'quantity'
    or v_item.source_kind <> 'universal_unit' then
    raise exception 'La línea cambió o su unidad histórica requiere otra revisión.';
  end if;

  select * into strict v_product
  from public.products
  where id = v_item.product_id
  for share;

  select u.* into v_base
  from public.qb_product_unit_settings s
  join public.qb_units u on u.id = coalesce(s.base_inventory_unit_id, s.inventory_unit_id, s.base_unit_id)
    and u.is_active
  where s.product_id = v_item.product_id
  for share of s, u;

  if v_base.id is null then
    raise exception 'El producto no tiene una unidad física de inventario activa.';
  end if;

  -- p_allowed_unit_id can be either an allowed_unit row ID or a qb_units ID matching source_label
  select * into v_allowed_row
  from public.qb_product_allowed_units a
  where a.id = p_allowed_unit_id
    and a.product_id = v_item.product_id
    and a.usage_context = 'pedido'
    and a.is_active
    and a.unit_id is not null;

  if v_allowed_row.id is not null then
    select * into v_source from public.qb_units where id = v_allowed_row.unit_id and is_active;
    v_allowed := v_allowed_row.id;
  else
    select * into v_source
    from public.qb_units u
    where u.id = p_allowed_unit_id
      and u.is_active
      and upper(trim(u.symbol)) = upper(trim(v_item.source_label));
    v_allowed := v_item.allowed_unit_id;
  end if;

  if v_source.id is null or upper(trim(v_source.symbol)) <> upper(trim(v_item.source_label)) then
    -- Fallback to the order item's captured source_unit_id if it matches source_label
    select * into v_source
    from public.qb_units u
    where u.id = v_item.source_unit_id
      and u.is_active
      and upper(trim(u.symbol)) = upper(trim(v_item.source_label));
    v_allowed := v_item.allowed_unit_id;
  end if;

  if v_source.id is null then
    raise exception 'El producto debe tener una unidad comercial activa equivalente a %.', v_item.source_label;
  end if;

  select * into v_comp
  from private.resolve_qb_unit_compatibility(
    v_item.product_id,
    v_base.id,
    coalesce(v_product.controls_actual_weight, false),
    v_source.id,
    null
  );

  if not coalesce(v_comp.is_valid, false) then
    raise exception '%', coalesce(v_comp.error_message, 'La unidad comercial e inventario no son compatibles.');
  end if;

  select * into v_prep from public.qb_order_preparation_items where order_item_id = v_item.id for update;
  select * into v_delivery from public.qb_order_delivery_items where order_item_id = v_item.id for update;

  if (v_prep.actual_quantity > 0 and upper(trim(v_prep.actual_source_label)) is distinct from upper(trim(v_item.source_label)))
    or (v_delivery.delivered_quantity > 0 and upper(trim(v_delivery.source_label)) is distinct from upper(trim(v_item.source_label))) then
    raise exception 'Las cantidades históricas se registraron con otra unidad comercial.';
  end if;

  v_before := jsonb_build_object('order', to_jsonb(v_item), 'preparation', to_jsonb(v_prep), 'delivery', to_jsonb(v_delivery));

  if v_comp.mode = 'deferred_weight' then
    select private.qb_weight_unit_kg_factor(v_base.code, v_base.name, v_base.symbol) into v_base_kg_factor;
    v_after := jsonb_build_object(
      'mode', 'deferred_weight',
      'physical_measurement_required', true,
      'commercial_quantity', v_item.requested_quantity,
      'commercial_unit', v_item.source_label,
      'factor', null,
      'base_unit', v_base.symbol,
      'ordered_base', null,
      'prepared_base', case
        when v_prep.actual_weight_kg is not null and v_prep.actual_weight_kg > 0 then
          round(v_prep.actual_weight_kg / coalesce(v_base_kg_factor, 1), 6)
        else null
      end,
      'delivery_base', case
        when v_delivery.actual_weight_kg is not null and v_delivery.actual_weight_kg > 0 then
          round(v_delivery.actual_weight_kg / coalesce(v_base_kg_factor, 1), 6)
        else 0
      end
    );

    if not coalesce(p_apply, false) then
      return jsonb_build_object(
        'applied', false,
        'previous_factor', v_item.conversion_factor_to_base,
        'previous_ordered_base', v_item.base_quantity,
        'proposed', v_after,
        'preparation_version', v_prep.row_version,
        'delivery_version', v_delivery.row_version
      );
    end if;

    if p_expected_factor is not null
      or p_expected_preparation_version is distinct from v_prep.row_version
      or p_expected_delivery_version is distinct from v_delivery.row_version
      or coalesce(length(trim(p_reason)), 0) not between 3 and 500 then
      raise exception 'Confirma la activación de peso físico diferido e indica el motivo de la corrección.';
    end if;

    update public.qb_order_items
    set allowed_unit_id = v_allowed,
        source_unit_id = v_source.id,
        base_unit_id = v_base.id,
        base_unit_symbol = v_base.symbol,
        base_quantity = null,
        conversion_factor_to_base = null,
        conversion_snapshot_id = null,
        physical_measurement_required = true,
        row_version = row_version + 1
    where id = v_item.id;

    if v_prep.id is not null then
      update public.qb_order_preparation_items
      set requested_base_unit_id = v_base.id,
          requested_base_unit_symbol = v_base.symbol,
          requested_base_quantity = null,
          physical_measurement_required = true,
          actual_allowed_unit_id = case when actual_quantity > 0 then v_allowed else null end,
          actual_source_unit_id = case when actual_quantity > 0 then v_source.id else null end,
          actual_base_unit_id = case when actual_quantity > 0 then v_base.id else null end,
          actual_base_unit_symbol = case when actual_quantity > 0 then v_base.symbol else null end,
          actual_base_quantity = case
            when actual_quantity > 0 and actual_weight_kg is not null and actual_weight_kg > 0 then
              round(actual_weight_kg / coalesce(v_base_kg_factor, 1), 6)
            else null
          end,
          actual_weight_kg = case when actual_quantity > 0 and actual_weight_kg > 0 then actual_weight_kg else null end,
          conversion_factor_to_base = null,
          conversion_snapshot_id = null,
          origin_plan_confirmed = false,
          planned_pending_base_quantity = 0,
          planned_external_base_quantity = 0,
          planned_review_base_quantity = 0,
          preparation_check = false,
          row_version = row_version + 1
      where id = v_prep.id;
    end if;

    if v_delivery.id is not null then
      update public.qb_order_delivery_items
      set base_unit_id = v_base.id,
          base_unit_symbol = v_base.symbol,
          conversion_factor_to_base = null,
          physical_measurement_required = true,
          prepared_base_quantity_snapshot = coalesce((v_after->>'prepared_base')::numeric, 0),
          delivered_base_quantity = coalesce((v_after->>'delivery_base')::numeric, 0),
          externally_sourced_quantity = 0,
          externally_sourced_base_quantity = 0,
          warehouse_used_base_quantity = 0,
          pending_incoming_base_quantity = 0,
          external_definitive_base_quantity = 0,
          origin_review_base_quantity = coalesce((v_after->>'delivery_base')::numeric, 0),
          source_origin_confirmed = false,
          delivery_check = false,
          row_version = row_version + 1
      where id = v_delivery.id;
    end if;

    if v_prep.id is not null then
      update public.qb_orders set status = 'en_preparacion' where id = v_order.id;
      update public.qb_order_preparations set status = 'en_preparacion' where id = v_prep.preparation_id;
    end if;

    insert into public.audit_logs(user_id, action, entity_type, entity_id, metadata)
    values (
      auth.uid(),
      'review_qb_historical_order_equivalence',
      'qb_order_item',
      v_item.id,
      jsonb_build_object('reason', trim(p_reason), 'before', v_before, 'after', v_after, 'mode', 'deferred_weight')
    );

    return jsonb_build_object('applied', true, 'proposed', v_after);
  end if;

  -- Mode A: known_conversion (e.g. ARROBA -> 11.25 KG)
  v_factor := v_comp.conversion_factor;
  select private.qb_weight_unit_kg_factor(v_base.code, v_base.name, v_base.symbol) into v_base_kg_factor;

  v_after := jsonb_build_object(
    'mode', 'known_conversion',
    'physical_measurement_required', false,
    'commercial_quantity', v_item.requested_quantity,
    'commercial_unit', v_item.source_label,
    'factor', v_factor,
    'base_unit', v_base.symbol,
    'ordered_base', round(v_item.requested_quantity * v_factor, 6),
    'prepared_base', case when v_prep.id is null then null else round(coalesce(v_prep.actual_quantity, 0) * v_factor, 6) end,
    'delivery_base', case
      when v_delivery.id is null then null
      when v_delivery.actual_weight_kg is not null and v_base_kg_factor is not null and v_product.controls_actual_weight then
        round(v_delivery.actual_weight_kg / v_base_kg_factor, 6)
      else round(coalesce(v_delivery.delivered_quantity, 0) * v_factor, 6)
    end
  );

  if not coalesce(p_apply, false) then
    return jsonb_build_object(
      'applied', false,
      'previous_factor', v_item.conversion_factor_to_base,
      'previous_ordered_base', v_item.base_quantity,
      'proposed', v_after,
      'preparation_version', v_prep.row_version,
      'delivery_version', v_delivery.row_version
    );
  end if;

  if p_expected_factor is distinct from v_factor
    or p_expected_preparation_version is distinct from v_prep.row_version
    or p_expected_delivery_version is distinct from v_delivery.row_version
    or coalesce(length(trim(p_reason)), 0) not between 3 and 500 then
    raise exception 'Confirma el factor mostrado e indica el motivo de la corrección.';
  end if;

  insert into public.qb_conversion_snapshots(
    source_table, source_id, product_id, dimension_code, source_kind,
    source_unit_id, source_label, source_quantity, base_unit_id, base_unit_symbol,
    base_quantity, conversion_factor_to_base, snapshot, created_by
  ) values (
    'qb_order_items', v_item.id, v_item.product_id, 'pedido', 'universal_unit',
    v_source.id, v_item.source_label, v_item.requested_quantity, v_base.id, v_base.symbol,
    round(v_item.requested_quantity * v_factor, 6), v_factor, v_after, auth.uid()
  ) returning id into v_snapshot;

  update public.qb_order_items
  set allowed_unit_id = v_allowed,
      source_unit_id = v_source.id,
      base_unit_id = v_base.id,
      base_unit_symbol = v_base.symbol,
      base_quantity = round(requested_quantity * v_factor, 6),
      conversion_factor_to_base = v_factor,
      conversion_snapshot_id = v_snapshot,
      physical_measurement_required = false,
      row_version = row_version + 1
  where id = v_item.id;

  if v_prep.id is not null then
    update public.qb_order_preparation_items
    set requested_base_unit_id = v_base.id,
        requested_base_unit_symbol = v_base.symbol,
        requested_base_quantity = round(requested_quantity * v_factor, 6),
        physical_measurement_required = false,
        actual_allowed_unit_id = case when actual_quantity > 0 then v_allowed else null end,
        actual_source_unit_id = case when actual_quantity > 0 then v_source.id else null end,
        actual_base_unit_id = case when actual_quantity > 0 then v_base.id else null end,
        actual_base_unit_symbol = case when actual_quantity > 0 then v_base.symbol else null end,
        actual_base_quantity = round(coalesce(actual_quantity, 0) * v_factor, 6),
        conversion_factor_to_base = case when actual_quantity > 0 then v_factor else null end,
        conversion_snapshot_id = case when actual_quantity > 0 then v_snapshot else null end,
        origin_plan_confirmed = false,
        planned_pending_base_quantity = 0,
        planned_external_base_quantity = 0,
        planned_review_base_quantity = round(greatest(requested_quantity - coalesce(actual_quantity, 0), 0) * v_factor, 6),
        preparation_check = false,
        row_version = row_version + 1
    where id = v_prep.id;
  end if;

  if v_delivery.id is not null then
    update public.qb_order_delivery_items
    set base_unit_id = v_base.id,
        base_unit_symbol = v_base.symbol,
        conversion_factor_to_base = v_factor,
        physical_measurement_required = false,
        prepared_base_quantity_snapshot = round(prepared_quantity_snapshot * v_factor, 6),
        delivered_base_quantity = coalesce((v_after->>'delivery_base')::numeric, 0),
        externally_sourced_quantity = 0,
        externally_sourced_base_quantity = 0,
        warehouse_used_base_quantity = 0,
        pending_incoming_base_quantity = 0,
        external_definitive_base_quantity = 0,
        origin_review_base_quantity = coalesce((v_after->>'delivery_base')::numeric, 0),
        source_origin_confirmed = false,
        delivery_check = false,
        row_version = row_version + 1
    where id = v_delivery.id;
  end if;

  if v_prep.id is not null then
    update public.qb_orders set status = 'en_preparacion' where id = v_order.id;
    update public.qb_order_preparations set status = 'en_preparacion' where id = v_prep.preparation_id;
  end if;

  insert into public.audit_logs(user_id, action, entity_type, entity_id, metadata)
  values (
    auth.uid(),
    'review_qb_historical_order_equivalence',
    'qb_order_item',
    v_item.id,
    jsonb_build_object('reason', trim(p_reason), 'before', v_before, 'after', v_after, 'conversion_snapshot_id', v_snapshot)
  );

  return jsonb_build_object('applied', true, 'proposed', v_after);
end;
$$;

-- ============================================================================
-- 8. Guard canonical 'unidad' purchase mappings against 1 CAJA = 1 UNIDAD
-- ============================================================================
create or replace function public.ensure_qb_reception_unit_for_purchase(
  p_product_id uuid,
  p_unit_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  v_user_id uuid := auth.uid();
  v_role text;
  v_base_unit public.qb_units%rowtype;
  v_dimension_id uuid;
  v_dimension_code text;
  v_unit public.qb_units%rowtype;
  v_mapping_id uuid;
  v_inserted boolean := false;
begin
  select role into v_role
  from public.profiles
  where id = v_user_id and is_active = true;
  if v_user_id is null or not coalesce(v_role in ('administrador', 'inventario', 'supervisor'), false) then
    raise exception 'No tienes permisos para usar unidades de recepción en compras.';
  end if;

  select base.*
  into v_base_unit
  from public.products product
  join public.qb_product_unit_settings settings on settings.product_id = product.id
  join public.qb_units base on base.id = coalesce(settings.base_inventory_unit_id, settings.inventory_unit_id, settings.base_unit_id)
  where product.id = p_product_id
    and product.is_active = true
    and settings.is_qb_active = true
    and base.is_active = true
  for share of product, settings, base;
  if v_base_unit.id is null then
    raise exception 'El producto no tiene una unidad base física activa.';
  end if;

  v_dimension_id := v_base_unit.dimension_id;
  select code into v_dimension_code
  from public.qb_unit_dimensions where id = v_dimension_id;
  if v_dimension_id is null or v_dimension_code is null then
    raise exception 'No se pudo determinar la dimensión física de la unidad base.';
  end if;

  select * into v_unit
  from public.qb_units
  where id = p_unit_id and is_active = true
  for share;
  if v_unit.id is null
    or v_unit.dimension_id is distinct from v_dimension_id
    or upper(replace(replace(trim(v_unit.symbol), '.', ''), ' ', '')) in ('BS', 'BOB')
    or (v_dimension_code = 'legacy_dump' and p_unit_id is distinct from v_base_unit.id)
    or (
      v_dimension_code = 'unidad'
      and p_unit_id is distinct from v_base_unit.id
      and v_unit.conversion_factor_to_base = 1
      and v_base_unit.conversion_factor_to_base = 1
    ) then
    raise exception 'La unidad seleccionada no es física o no tiene una equivalencia segura con el producto.';
  end if;

  select id, is_active into v_mapping_id, v_inserted
  from public.qb_product_allowed_units
  where product_id = p_product_id
    and usage_context = 'recepcion'
    and unit_id = p_unit_id
  for update;

  if v_mapping_id is not null then
    if not v_inserted then
      raise exception 'Esta unidad está deshabilitada para recepción de este producto.';
    end if;
    return v_mapping_id;
  end if;

  insert into public.qb_product_allowed_units (
    product_id, usage_context, unit_id, is_default, is_active,
    sort_order, notes, created_by, updated_by
  ) values (
    p_product_id, 'recepcion', p_unit_id, false, true,
    1000, 'Habilitada al seleccionar una unidad física compatible en Hoja de Compras.',
    v_user_id, v_user_id
  )
  on conflict (product_id, usage_context, unit_id) where unit_id is not null
  do nothing
  returning id into v_mapping_id;

  if v_mapping_id is not null then
    v_inserted := true;
  else
    select id, is_active into v_mapping_id, v_inserted
    from public.qb_product_allowed_units
    where product_id = p_product_id
      and usage_context = 'recepcion'
      and unit_id = p_unit_id
    for update;
    if v_mapping_id is null or not v_inserted then
      raise exception 'No se pudo habilitar la unidad de recepción.';
    end if;
  end if;

  if v_inserted then
    insert into public.audit_logs (user_id, action, entity_type, entity_id, metadata)
    values (
      v_user_id,
      'create_qb_reception_unit',
      'product',
      p_product_id,
      jsonb_build_object(
        'allowed_unit_id', v_mapping_id,
        'unit_id', p_unit_id,
        'source', 'warehouse_purchase_selection'
      )
    );
  end if;

  return v_mapping_id;
end;
$$;

commit;
