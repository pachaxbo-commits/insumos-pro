-- Isolated PostgreSQL smoke fixture, not the full application RPCs. Never Production.
create role authenticated;
create function public.create_qb_warehouse_purchase_draft(
 p_unit_cost numeric, p_kind text, p_source_factor numeric, p_package_factor numeric,
 p_inventory_factor numeric, p_reference_factor numeric
) returns numeric language plpgsql security definer set search_path = pg_catalog as $function$
declare
 v_kind text := p_kind;
 v_source_kind text := p_kind;
 v_source_unit record;
 v_base_unit record;
 v_presentation record;
 v_reference_unit record;
 v_factor numeric := p_inventory_factor;
begin
 select p_source_factor as conversion_factor_to_base into v_source_unit;
 select 1::numeric as conversion_factor_to_base into v_base_unit;
 select p_package_factor as conversion_factor_to_base into v_presentation;
 select p_reference_factor as conversion_factor_to_base into v_reference_unit;
 return round(p_unit_cost * v_reference_unit.conversion_factor_to_base
   / (v_factor * v_base_unit.conversion_factor_to_base), 8);
end;
$function$;
revoke all on function public.create_qb_warehouse_purchase_draft(numeric,text,numeric,numeric,numeric,numeric) from public;
grant execute on function public.create_qb_warehouse_purchase_draft(numeric,text,numeric,numeric,numeric,numeric) to authenticated;

create function public.update_qb_warehouse_purchase_draft(
 p_unit_cost numeric, p_kind text, p_source_factor numeric, p_package_factor numeric,
 p_inventory_factor numeric, p_reference_factor numeric
) returns numeric language plpgsql security definer set search_path = pg_catalog as $function$
declare
 v_kind text := p_kind;
 v_source_kind text := p_kind;
 v_source_unit record;
 v_base_unit record;
 v_presentation record;
 v_reference_unit record;
 v_factor numeric := p_inventory_factor;
begin
 select p_source_factor as conversion_factor_to_base into v_source_unit;
 select 1::numeric as conversion_factor_to_base into v_base_unit;
 select p_package_factor as conversion_factor_to_base into v_presentation;
 select p_reference_factor as conversion_factor_to_base into v_reference_unit;
 return round(p_unit_cost * v_reference_unit.conversion_factor_to_base
   / (v_factor * v_base_unit.conversion_factor_to_base), 8);
end;
$function$;
revoke all on function public.update_qb_warehouse_purchase_draft(numeric,text,numeric,numeric,numeric,numeric) from public;
grant execute on function public.update_qb_warehouse_purchase_draft(numeric,text,numeric,numeric,numeric,numeric) to authenticated;

create function public.rectify_qb_confirmed_warehouse_purchase(
 p_unit_cost numeric, p_kind text, p_source_factor numeric, p_package_factor numeric,
 p_inventory_factor numeric, p_reference_factor numeric
) returns numeric language plpgsql security definer set search_path = pg_catalog as $function$
declare
 v_kind text := p_kind;
 v_source_kind text := p_kind;
 v_source_unit record;
 v_base_unit record;
 v_presentation record;
 v_reference_unit record;
 v_factor numeric := p_inventory_factor;
begin
 select p_source_factor as conversion_factor_to_base into v_source_unit;
 select 1::numeric as conversion_factor_to_base into v_base_unit;
 select p_package_factor as conversion_factor_to_base into v_presentation;
 select p_reference_factor as conversion_factor_to_base into v_reference_unit;
 return round(p_unit_cost * v_reference_unit.conversion_factor_to_base
   / (v_factor * v_base_unit.conversion_factor_to_base), 8);
end;
$function$;
revoke all on function public.rectify_qb_confirmed_warehouse_purchase(numeric,text,numeric,numeric,numeric,numeric) from public;
grant execute on function public.rectify_qb_confirmed_warehouse_purchase(numeric,text,numeric,numeric,numeric,numeric) to authenticated;

create table public.qa_reference_before as
select oid, proname, prosrc, proacl, prosecdef, proconfig from pg_proc
where pronamespace='public'::regnamespace and proname in
 ('create_qb_warehouse_purchase_draft','update_qb_warehouse_purchase_draft','rectify_qb_confirmed_warehouse_purchase');
