-- Authorized project: tekfwbhvqtojpfqusosg. Read-only; no actor filter or backfill.
begin transaction read only;
set local statement_timeout = '15s';
with sources as (
 select line.id, receipt.receipt_date, receipt.status, product.name as product,
   line.source_kind, line.source_label, line.unit_cost, line.total_cost,
   line.reference_unit_id, line.reference_price, line.reference_price_origin,
   line.actual_base_quantity_recorded, line.base_quantity,
   coalesce(actor.full_name ilike '%mica%', false) as actor_name_matches_mica,
   actor.role as actor_role,
   source.code as source_unit, target.code as reference_unit,
   base.code as inventory_unit, base.symbol as inventory_unit_symbol, target.symbol as reference_unit_symbol, dimension.code as source_dimension,
   coalesce(source.dimension_id, presentation_base.dimension_id, base.dimension_id) as physical_dimension_id,
   target.dimension_id as reference_dimension_id, target.conversion_factor_to_base as reference_factor,
   base.conversion_factor_to_base as inventory_factor,
   case when line.source_kind='universal_unit' then source.conversion_factor_to_base
     when line.source_kind='product_presentation' then presentation.conversion_factor_to_base * presentation_base.conversion_factor_to_base
   end as commercial_factor,
   presentation.name as presentation_name, presentation.conversion_factor_to_base as presentation_factor,
   mapping.is_active as mapping_active
 from public.qb_merchandise_receipt_lines line
 join public.qb_merchandise_receipts receipt on receipt.id=line.receipt_id
 join public.products product on product.id=line.product_id
 left join public.profiles actor on actor.id=receipt.created_by
 left join public.qb_units source on source.id=line.source_unit_id
 left join public.qb_units base on base.id=line.base_unit_id
 left join public.qb_units target on target.id=line.reference_unit_id
 left join public.qb_product_presentations presentation on presentation.id=line.product_presentation_id
 left join public.qb_units presentation_base on presentation_base.id=presentation.base_unit_id
 left join public.qb_unit_dimensions dimension on dimension.id=coalesce(source.dimension_id,presentation_base.dimension_id,base.dimension_id)
 left join public.qb_product_allowed_units mapping on mapping.id=line.allowed_unit_id
 where line.is_warehouse_purchase and receipt.status <> 'anulado'
), calculated as (
 select sources.*,
   case when source_dimension <> 'legacy_dump' and physical_dimension_id=reference_dimension_id then
     case when commercial_factor > 0 then round(unit_cost * reference_factor/commercial_factor,8)
       when source_kind='commercial_unmeasured' and actual_base_quantity_recorded and base_quantity>0
         then round(total_cost*reference_factor/(base_quantity*inventory_factor),8)
     end
   end as expected_selected_reference,
   case when source_dimension <> 'legacy_dump' then
     case when commercial_factor>0 then round(unit_cost*arroba.conversion_factor_to_base/commercial_factor,8)
       when source_kind='commercial_unmeasured' and actual_base_quantity_recorded and base_quantity>0
         then round(total_cost*arroba.conversion_factor_to_base/(base_quantity*inventory_factor),8)
     end
   end as informative_arroba_not_assumed_selected
 from sources left join lateral (
   select conversion_factor_to_base from public.qb_units
   where dimension_id=sources.physical_dimension_id and code='arroba' and is_active limit 1
 ) arroba on true
), classified as (
 select calculated.*,
   status='confirmado' as historical_change_requires_rectification,
   array_remove(array[
     case when source_dimension='legacy_dump' or (reference_unit_id is not null and physical_dimension_id is distinct from reference_dimension_id)
       then 'Unidad antigua incompatible' end,
     case when reference_price_origin='manual' and reference_price is not null
       then 'Referencia manual registrada: conservar; intencion no inferida' end,
     case when source_kind in ('commercial_unmeasured','product_presentation') and coalesce(commercial_factor,0)<=0
       and not (actual_base_quantity_recorded and base_quantity>0)
       then 'Presentacion sin equivalencia y sin medicion' end,
     case when status='confirmado' and reference_price_origin is distinct from 'manual'
       and (reference_price is null or reference_unit_id is null or expected_selected_reference is null
         or abs(reference_price-expected_selected_reference)>0.0000001)
       then 'Compra historica: rectificacion auditada si se decide corregir' end,
     case when source_dimension <> 'legacy_dump' and commercial_factor>0
       and (reference_price is null or (expected_selected_reference is not null and abs(reference_price-expected_selected_reference)>0.0000001))
       and reference_price_origin is distinct from 'manual'
       then 'Falta de calculo automatico' end
   ],null) as findings,
   case
   when source_dimension='legacy_dump' or (reference_unit_id is not null and physical_dimension_id is distinct from reference_dimension_id)
     then 'Unidad antigua incompatible'
   when reference_price_origin='manual' and reference_price is not null and reference_unit_id is not null
     then 'Referencia manual legitima: conservar; no inferir error por diferencia'
   when source_kind in ('commercial_unmeasured','product_presentation') and coalesce(commercial_factor,0)<=0
     and not (actual_base_quantity_recorded and base_quantity>0)
     then 'Presentacion sin equivalencia'
   when status='confirmado' and (reference_price is null or reference_unit_id is null or expected_selected_reference is null
     or abs(reference_price-expected_selected_reference)>0.0000001)
     then 'Compra historica que requiere revision y eventual rectificacion'
   when reference_price is null or reference_unit_id is null or (expected_selected_reference is not null
     and abs(reference_price-expected_selected_reference)>0.0000001)
     then 'Falta de calculo automatico o seleccion referencial no conservada'
   else 'Coherente: sin correccion propuesta'
 end as classification
 from calculated
)
select jsonb_build_object(
 'authorized_project','tekfwbhvqtojpfqusosg',
 'transaction_read_only',current_setting('transaction_read_only'),
 'migration_count',(select count(*) from supabase_migrations.schema_migrations),
 'rpc_contracts',(select jsonb_agg(jsonb_build_object('name',p.proname,'body_md5',md5(p.prosrc),
   'signature',pg_get_function_identity_arguments(p.oid),'result',pg_get_function_result(p.oid),
   'acl',p.proacl::text,'securityDefiner',p.prosecdef,'config',p.proconfig) order by p.proname)
   from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public'
   and p.proname in ('create_qb_warehouse_purchase_draft','update_qb_warehouse_purchase_draft','rectify_qb_confirmed_warehouse_purchase')),
 'scope','Todas las compras no anuladas, cualquier actor, incluidas referencias vacias y presentaciones',
 'count',(select count(*) from classified),
 'cases',coalesce((select jsonb_agg(to_jsonb(c) order by receipt_date desc,id) from (select * from classified limit 500) c),'[]'::jsonb)
) as diagnostic;
rollback;
