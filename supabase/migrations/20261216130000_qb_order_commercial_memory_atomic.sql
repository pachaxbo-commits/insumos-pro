begin;
-- Selecting a label has no RPC. Only a successfully saved operation may remember it.
revoke all on function public.ensure_qb_order_commercial_unit(uuid,text) from public,anon,authenticated;

create or replace function public.save_qb_internal_order_commercial(p_operation text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog as $$
declare items jsonb := '[]'; item jsonb; resolved uuid; result jsonb;
begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','supervisor'),false) then
  raise exception 'No tienes permiso para guardar pedidos.' using errcode='42501';
 end if;
 if p_operation not in ('create','edit','edit_prepared') or p_operation is null then raise exception 'Operación no válida.'; end if;
 if p_operation<>'create' and public.current_user_role() not in ('admin','administrador') then
  raise exception 'No tienes permiso para editar pedidos.' using errcode='42501';
 end if;
 if jsonb_typeof(p_payload->'p_items') is distinct from 'array' then raise exception 'Agrega productos válidos.'; end if;
 if jsonb_array_length(p_payload->'p_items') not between 1 and 100 then raise exception 'Cantidad de líneas no válida.'; end if;
 begin
  -- Stable lock order for concurrent multi-product saves. Preserve line order below.
  for item in select value from jsonb_array_elements(p_payload->'p_items') order by value->>'product_id',value->>'allowed_unit_id' loop
   if left(item->>'allowed_unit_id',11)='commercial:' then
    perform public.ensure_qb_order_commercial_unit((item->>'product_id')::uuid,substr(item->>'allowed_unit_id',12));
   end if;
  end loop;
  for item in select value from jsonb_array_elements(p_payload->'p_items') loop
   if left(item->>'allowed_unit_id',11)='commercial:' then
    resolved:=public.ensure_qb_order_commercial_unit((item->>'product_id')::uuid,substr(item->>'allowed_unit_id',12));
    item:=jsonb_set(item,'{allowed_unit_id}',to_jsonb(resolved::text));
   end if;
   items:=items||jsonb_build_array(item);
  end loop;
  if p_operation='create' then
   select jsonb_agg(to_jsonb(r)) into result from public.create_qb17_internal_catalog_order_with_date(
    p_payload->>'p_order_mode',(p_payload->>'p_customer_account_id')::uuid,(p_payload->>'p_customer_location_id')::uuid,
    p_payload->>'p_business_name',p_payload->>'p_full_name',p_payload->>'p_phone',p_payload->>'p_email',p_payload->>'p_address',
    p_payload->>'p_location_label',p_payload->>'p_location_reference',p_payload->>'p_customer_notes',
    (p_payload->>'p_operational_date')::date,items,p_payload->>'p_idempotency_key') r;
   if result is null or exists(select 1 from jsonb_array_elements(result) r where r->>'result_code' not in ('created','already_created') or r->>'created_order_id' is null) then
    -- Original creation can return a validation result rather than raise. Undo memory too.
    raise exception using errcode='QB035',message='Order not saved';
   end if;
  elsif p_operation='edit' then
   result:=public.admin_update_qb_internal_order((p_payload->>'p_order_id')::uuid,(p_payload->>'p_expected_updated_at')::timestamptz,
    p_payload->>'p_customer_notes',(p_payload->>'p_operational_date')::date,items);
  else
   result:=public.admin_update_qb_internal_order_after_preparation((p_payload->>'p_order_id')::uuid,(p_payload->>'p_expected_updated_at')::timestamptz,
    (p_payload->>'p_operational_date')::date,p_payload->>'p_customer_notes',p_payload->>'p_reason',items,p_payload->>'p_idempotency_key');
  end if;
 exception when sqlstate 'QB035' then return result;
 end;
 return result;
end $$;
revoke all on function public.save_qb_internal_order_commercial(text,jsonb) from public,anon;
grant execute on function public.save_qb_internal_order_commercial(text,jsonb) to authenticated;
commit;
