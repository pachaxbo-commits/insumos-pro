-- Production authorized ONLY for project tekfwbhvqtojpfqusosg.
-- Read-only diagnostic; no backfill. Historical manual prices are not errors.
begin transaction read only;
with candidates as (
 select line.id, receipt.receipt_date, receipt.status, product.name as product,
   line.source_kind, line.source_label, line.unit_cost, line.reference_price,
   line.reference_price_origin, line.conversion_factor_to_base,
   source.symbol as source_symbol, target.symbol as reference_symbol,
   dimension.code as dimension_code,
   case when source.dimension_id = target.dimension_id
     and dimension.code <> 'legacy_dump' and source.conversion_factor_to_base > 0
     then round(line.unit_cost * target.conversion_factor_to_base /
       source.conversion_factor_to_base, 8)
   end as expected_reference
 from public.qb_merchandise_receipt_lines line
 join public.qb_merchandise_receipts receipt on receipt.id = line.receipt_id
 join public.profiles actor on actor.id = receipt.created_by
 join public.products product on product.id = line.product_id
 left join public.qb_units source on source.id = line.source_unit_id
 left join public.qb_units base on base.id = line.base_unit_id
 left join public.qb_unit_dimensions dimension on dimension.id = source.dimension_id
 join public.qb_units target on target.id = line.reference_unit_id
 where line.is_warehouse_purchase and receipt.status <> 'anulado'
   and actor.full_name ilike '%mica%'
   and lower(source.code) = 'kg' and lower(target.code) = 'arroba'
   and line.unit_cost is not null
)
select *, case
 when reference_price_origin = 'manual' then 'Intervención administrativa: revisar intención manual; no corregir automáticamente'
 when dimension_code = 'legacy_dump' then 'Configuración heredada: no inferir equivalencias'
 when expected_reference is null then 'Falta equivalencia física válida'
 when reference_price is null then 'Falta cálculo guardado'
 when abs(reference_price - expected_reference) > 0.0000001 then 'Referencia calculada incoherente: revisar histórico y configuración vigente'
 else 'Coherente' end as classification
from candidates
where reference_price is null or expected_reference is null
 or abs(reference_price - expected_reference) > 0.0000001
order by receipt_date desc limit 50;
rollback;
