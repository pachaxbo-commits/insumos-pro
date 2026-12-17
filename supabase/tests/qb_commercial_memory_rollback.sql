begin;
create function pg_temp.memory_sale(p_product uuid,p_allowed uuid,p_quantity numeric,p_weight numeric)
returns uuid language plpgsql as $$
declare cust uuid:=current_setting('qa.memory_customer')::uuid; loc uuid:=current_setting('qa.memory_location')::uuid;
 ord uuid; item uuid; kg uuid; stamp timestamptz; receipt uuid; key text:=gen_random_uuid()::text;
 base_qty numeric;
begin
 select id into kg from qb_units where code='kg';
 select created_order_id into strict ord from create_qb_internal_catalog_order('registered',cust,loc,null,null,null,null,null,null,null,'QA simple',
 jsonb_build_array(jsonb_build_object('product_id',p_product,'allowed_unit_id',p_allowed,'quantity',p_quantity)),gen_random_uuid()::text);
 select id into strict item from qb_order_items where order_id=ord;
 perform save_qb_matrix_preparation_with_check_reset(item,0,p_quantity,true,p_weight,case when p_weight is null then null else kg end,
 case when p_weight is null then null else 1 end,false,'original','QA',0,0,0,true,false,false,gen_random_uuid()::text);
 select updated_at into stamp from qb_orders where id=ord;
 perform finalize_qb_matrix_preparation(ord,stamp,gen_random_uuid()::text);
 select actual_base_quantity into base_qty from qb_order_preparation_items where order_item_id=item;
 perform save_qb_matrix_delivery_origin_with_weight_snapshot(item,0,0,p_quantity,true,null,null,null,false,'original','QA',base_qty,0,0,0,true,gen_random_uuid()::text);
 if p_weight is not null and not exists(select 1 from qb_order_delivery_items where order_item_id=item and actual_weight_kg=p_weight) then raise exception 'Delivery did not reuse preparation weight'; end if;
 select updated_at into stamp from qb_orders where id=ord;
 perform confirm_qb_matrix_delivery(ord,stamp,key);
 perform confirm_qb_matrix_delivery(ord,stamp,key);
 receipt:=create_qb_receipt_line_draft(cust,array[ord]);
 if not exists(select 1 from qb_receipt_lines l join qb_order_items oi on oi.id=item
 where l.receipt_id=receipt and l.commercial_quantity_snapshot=p_quantity and l.commercial_unit_label_snapshot=oi.source_label)
 then raise exception 'Commercial unit or quantity lost in receipt'; end if;
 return receipt;
end $$;
do $$
declare actor uuid; kg uuid; arroba uuid; one_unit uuid; unitdim uuid;
 product uuid:=gen_random_uuid(); tomato uuid:=gen_random_uuid(); counted uuid:=gen_random_uuid(); papa uuid:=gen_random_uuid();
 cust uuid:=gen_random_uuid(); loc uuid:=gen_random_uuid(); receipt uuid; sale uuid; option uuid; option2 uuid; box uuid; reception uuid;
 input jsonb; old_stock numeric; count_before int; obs record; old_sale uuid; historical text;
begin
 select id into strict actor from profiles where role in ('admin','administrador') and is_active limit 1;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 select id into strict kg from qb_units where code='kg'; select id into strict arroba from qb_units where code='arroba';
 select id into strict one_unit from qb_units where code='unidad';
 insert into auth.users(id,email) values(cust,'qa-memory-'||cust||'@qa.invalid');
 insert into customer_accounts(id,email,full_name,business_name,responsible_name) values(cust,'qa-memory-'||cust||'@qa.invalid','Mica QA','Mica QA','QA');
 insert into qb_customer_locations(id,customer_account_id,address) values(loc,cust,'Dirección sintética QA');
 perform set_config('qa.memory_customer',cust::text,true);perform set_config('qa.memory_location',loc::text,true);
 insert into products(id,name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable,controls_actual_weight)
 select v.id,v.label,0,0,0,999,true,true,false from (values(product,'QA SACO simple'),(tomato,'QA TOMATE simple'),(counted,'QA UNIDAD simple'),(papa,'QA PAPA simple'))v(id,label);
 insert into qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,base_sale_price,is_qb_active,is_visible_in_qb_catalog)
 select id,case when id=counted then one_unit else kg end,case when id=counted then one_unit else kg end,
 case when id=counted then one_unit else kg end,case when id=counted then one_unit else kg end,20,true,true
 from products where id in(product,tomato,counted,papa);
 input:=jsonb_build_object('p_receipt_date',current_date,'p_product_id',product,'p_source_kind','commercial_unmeasured','p_source_label','SACO',
 'p_source_quantity',2,'p_base_unit_id',kg,'p_base_unit_symbol','KG','p_base_quantity',0,'p_conversion_factor',0,'p_unit_cost',225,'p_total_cost',450,'p_dimension_code','peso','p_snapshot','{}'::jsonb);
 receipt:=create_qb_measured_warehouse_purchase_draft(input,45,kg); perform confirm_qb_warehouse_purchase_draft(receipt);
 if (select stock_current from products where id=product)<>45 then raise exception 'Sack purchase stock';end if;
 if not exists(select 1 from qb_product_allowed_units a join qb_units u on u.id=a.unit_id where a.product_id=product and a.usage_context='recepcion' and u.symbol='SACO') then raise exception 'Purchase did not remember SACO';end if;
 option:=ensure_qb_order_commercial_unit(product,'SACO');option2:=ensure_qb_order_commercial_unit(product,'  saco ');
 if option<>option2 then raise exception 'Remembering unit is not idempotent';end if;
 begin update qb_units set conversion_factor_to_base=22.5 where id=(select unit_id from qb_product_allowed_units where id=option);raise exception 'Commercial tag became a global weight factor';
 exception when others then if sqlerrm='Commercial tag became a global weight factor' then raise;end if;end;
 update products set controls_actual_weight=false where id=product;
 option2:=ensure_qb_order_commercial_unit(product,'SACO');
 if option2<>option or not exists(select 1 from audit_logs where entity_id=product and action='remember_qb_commercial_unit' and (metadata->>'enabled_deferred_measurement')::boolean) then raise exception 'Deferred measurement activation was not audited';end if;
 if not exists(select 1 from get_qb17_public_catalog() c where c.product_id=product and c.allowed_unit_id=option) then raise exception 'Remembered sack absent from catalog';end if;
 sale:=pg_temp.memory_sale(product,option,1,21);
 if (select stock_current from products where id=product)<>24 or (select sum(remaining_quantity) from inventory_lots where product_id=product)<>24 then raise exception 'Sack delivery duplicated or wrong debit';end if;
 if not exists(select 1 from qb_receipt_lines where receipt_id=sale and cost_base_unit_snapshot=10 and actual_weight_kg=21 and commercial_unit_label_snapshot='SACO') then raise exception 'Sack receipt mismatch';end if;
 old_sale:=sale;select to_jsonb(l)::text into historical from qb_receipt_lines l where receipt_id=old_sale;
 -- A second purchase with a different measured weight never creates a fixed SACO factor.
 receipt:=create_qb_measured_warehouse_purchase_draft(input||jsonb_build_object('p_source_quantity',1,'p_total_cost',225),20,kg);
 if not exists(select 1 from private.resolve_qb_unit_compatibility(product,kg,true,(select unit_id from qb_product_allowed_units where id=option),null)c where c.physical_measurement_required and coalesce(c.conversion_factor,0)=0) then raise exception 'Prior average became fixed equivalence';end if;
 if exists(select 1 from qb_product_presentations where product_id=product) then raise exception 'Variable sack became fixed presentation';end if;
 -- An independently approved fixed SACO takes priority for new requests, leaving the old variable receipt intact.
 box:=save_qb_product_presentation(product,null,null,'SACO FIJO APROBADO QA','SACO',22.5,true,true,false,true);
 option2:=ensure_qb_order_commercial_unit(product,'SACO');
 if option2=option or not exists(select 1 from qb_product_allowed_units where id=option2 and presentation_id=box) then raise exception 'Fixed SACO did not take priority';end if;
 sale:=pg_temp.memory_sale(product,option2,1,null);
 if (select stock_current from products where id=product)<>1.5 then raise exception 'Fixed SACO physical debit mismatch';end if;
 if (select to_jsonb(l)::text from qb_receipt_lines l where receipt_id=old_sale) is distinct from historical then raise exception 'Fixed presentation changed the previous variable receipt';end if;
 -- Fixed TOMATE: no weighing and no additional measurement flag are required.
 box:=save_qb_product_presentation(tomato,null,null,'CAJA','CAJA',22.5,true,true,false,true);
 select id into strict reception from qb_product_allowed_units where presentation_id=box and usage_context='recepcion';
 receipt:=create_qb_warehouse_purchase_draft(current_date,tomato,reception,'product_presentation',null,box,'CAJA',2,kg,'KG',45,22.5,270,540,null,null,null,'QA','peso','{}'::jsonb);
 perform confirm_qb_warehouse_purchase_draft(receipt);perform confirm_qb_warehouse_purchase_draft(receipt);
 if exists(select 1 from qb_merchandise_receipt_lines where receipt_id=receipt and actual_base_quantity_recorded) then raise exception 'Estimate labelled real weighing';end if;
 option:=ensure_qb_order_commercial_unit(tomato,'CAJA');sale:=pg_temp.memory_sale(tomato,option,1,null);
 if (select stock_current from products where id=tomato)<>22.5 then raise exception 'Fixed box stock mismatch';end if;
 if not exists(select 1 from qb_receipt_lines where receipt_id=sale and commercial_quantity_snapshot=1 and commercial_unit_label_snapshot='CAJA' and delivered_base_quantity=22.5 and actual_weight_kg is null) then raise exception 'Fixed box asked for weighing or changed unit';end if;
 -- Count inventory remains count inventory; a SACO has no inferred unit content.
 begin perform ensure_qb_order_commercial_unit(counted,'SACO');raise exception 'Invented count equivalence';
 exception when others then if sqlerrm='Invented count equivalence' then raise;end if;end;
 option:=ensure_qb_order_commercial_unit(counted,'UNIDAD');
 insert into qb_product_allowed_units(product_id,usage_context,unit_id,is_active) values(counted,'recepcion',one_unit,true) returning id into reception;
 input:=input||jsonb_build_object('p_allowed_unit_id',reception,'p_product_id',counted,'p_source_kind','universal_unit','p_source_unit_id',one_unit,'p_source_label','UNIDAD','p_source_quantity',5,
 'p_base_unit_id',one_unit,'p_base_unit_symbol','UNIDAD','p_base_quantity',5,'p_conversion_factor',1,'p_unit_cost',10,'p_total_cost',50,'p_dimension_code','unidad',
 'p_observed_weight_value',2,'p_observed_weight_unit_id',(select id from qb_units where code='libra'));
 receipt:=create_qb_measured_warehouse_purchase_draft(input,null,null);perform confirm_qb_warehouse_purchase_draft(receipt);
 sale:=pg_temp.memory_sale(counted,option,2,null);
 if (select stock_current from products where id=counted)<>3 then raise exception 'Documentary mass changed count stock';end if;
 -- A SACO purchase for count inventory may retain its documentary KG while stock waits for real count.
 input:=input||jsonb_build_object('p_allowed_unit_id',null,'p_source_kind','commercial_unmeasured','p_source_unit_id',null,'p_source_label','SACO',
 'p_source_quantity',2,'p_base_quantity',0,'p_conversion_factor',0,'p_unit_cost',225,'p_total_cost',450,
 'p_observed_weight_value',45,'p_observed_weight_unit_id',kg);
 receipt:=create_qb_measured_warehouse_purchase_draft(input,null,null);
 if not exists(select 1 from qb_merchandise_receipt_lines l join get_qb_purchase_documented_weights(array[(select id from qb_merchandise_receipt_lines where receipt_id=receipt)])w on w.line_id=l.id
 where l.receipt_id=receipt and l.base_quantity=0 and not l.actual_base_quantity_recorded and w.weight_kilograms=45) then raise exception 'Documentary SACO was not retained safely'; end if;
 begin perform confirm_qb_warehouse_purchase_draft(receipt);raise exception 'Unknown sack count entered stock';
 exception when others then if sqlerrm='Unknown sack count entered stock' then raise;end if;end;
 if (select stock_current from products where id=counted)<>3 then raise exception 'Documentary SACO changed original count balance';end if;
 -- ARROBA remains commercial, KG is the physical basis; partial KG sale is independent.
 option:=ensure_qb_order_commercial_unit(papa,'ARROBA');
 insert into qb_product_allowed_units(product_id,usage_context,unit_id,is_active) values(papa,'recepcion',arroba,true) returning id into reception;
 receipt:=create_qb_warehouse_purchase_draft(current_date,papa,reception,'universal_unit',arroba,null,'ARROBA',2,kg,'KG',22.5,11.25,225,450,null,null,null,'QA','peso','{}'::jsonb);
 perform confirm_qb_warehouse_purchase_draft(receipt);sale:=pg_temp.memory_sale(papa,option,1,null);
 option:=ensure_qb_order_commercial_unit(papa,'KG');sale:=pg_temp.memory_sale(papa,option,2,null);
 if (select stock_current from products where id=papa)<>9.25 then raise exception 'ARROBA/KG stock mismatch';end if;
 if exists(select 1 from qb_product_unit_settings where product_id in(product,tomato,counted,papa) and base_sale_price<>20)
 or exists(select 1 from products where id in(product,tomato,counted,papa) and sale_price<>999) then raise exception 'Memory changed sale prices';end if;
 update qb_product_allowed_units set is_active=false where id=option;
 begin perform ensure_qb_order_commercial_unit(papa,'KG');raise exception 'Disabled mapping bypassed';
 exception when others then if sqlerrm='Disabled mapping bypassed' then raise;end if;end;
 perform set_config('request.jwt.claim.sub','',true);
 begin perform ensure_qb_order_commercial_unit(product,'SACO');raise exception 'Anonymous label registration';
 exception when insufficient_privilege then null;end;
 raise notice 'PASS five simple-use scenarios: fixed CAJA without weighing, variable SACO measured once, count plus documentary mass, ARROBA/KG, different sack weights; idempotence, FIFO, prices and permissions';
end $$;
rollback;
