begin transaction read only;
select current_setting('transaction_read_only') read_only,(select count(*) from supabase_migrations.schema_migrations) migrations,
coalesce(jsonb_agg(row_to_json(c)),'[]') cases from (
select left(l.id::text,8) id_prefix,l.product_name_snapshot product,l.base_unit_symbol,l.delivered_base_quantity,l.commercial_quantity_snapshot,l.commercial_unit_label_snapshot,l.actual_weight_kg,l.cost_base_unit_snapshot,l.cost_total_precise,l.sale_total_precise,d.code dimension,
s.source_kind,s.source_label,s.source_quantity,s.base_quantity,s.conversion_factor_to_base,(s.product_presentation_id is not null) presentation_proof
from qb_receipt_lines l left join qb_units u on u.id=l.base_unit_id left join qb_unit_dimensions d on d.id=u.dimension_id left join qb_conversion_snapshots s on s.id=l.conversion_snapshot_id
where upper(l.product_name_snapshot) in ('PAPA HOLANDESA GRANDE','PAPA HOLANDESA MEDIANA','PIMENTON ROJO','PIMENTÓN ROJO','TOMATE','NARANJA') order by l.created_at desc limit 25)c;
commit;