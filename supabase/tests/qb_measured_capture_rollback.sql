begin;
do $$
declare
 actor uuid; kg uuid; arroba uuid; lb uuid; unit_id uuid; dim uuid; product uuid:=gen_random_uuid(); counted uuid:=gen_random_uuid();
 box uuid; allowed uuid; receipt uuid; line public.qb_merchandise_receipt_lines%rowtype;
 purchase jsonb; base jsonb; before_count int; before_stock numeric;
begin
 select id into strict actor from profiles where is_active and role in ('admin','administrador') limit 1;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 select id into strict kg from qb_units where code='kg' and is_active;
 select id into strict arroba from qb_units where code='arroba' and is_active;
 select id into strict lb from qb_units where code='libra' and is_active;
 insert into products(id,name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable)
 values(product,'QA reunión SACO CAJA',0,0,0,999,true,true);
 insert into qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,is_qb_active)
 values(product,kg,kg,kg,arroba,true);
 base:=jsonb_build_object('p_receipt_date',current_date,'p_product_id',product,'p_source_kind','commercial_unmeasured',
 'p_source_label','SACO','p_source_quantity',2,'p_base_unit_id',kg,'p_base_unit_symbol','KG','p_base_quantity',0,
 'p_conversion_factor',0,'p_unit_cost',225,'p_total_cost',450,'p_reference_unit_id',arroba,'p_reference_price',112.5,
 'p_reference_price_origin','calculated','p_notes','QA reunión','p_dimension_code','peso','p_snapshot','{}'::jsonb);
 receipt:=public.create_qb_measured_warehouse_purchase_draft(base,45,kg);
 select * into strict line from qb_merchandise_receipt_lines where receipt_id=receipt;
 if line.source_quantity<>2 or line.total_cost<>450 or line.base_quantity<>45 or line.reference_price<>112.5
 or not line.actual_base_quantity_recorded then raise exception 'Measured sack persistence'; end if;
 if (select stock_current from products where id=product)<>0 then raise exception 'Draft altered stock'; end if;
 perform public.confirm_qb_warehouse_purchase_draft(receipt);
 if (select stock_current from products where id=product)<>45 or not exists(select 1 from inventory_lots where product_id=product and unit_cost=10 and remaining_quantity=45)
 then raise exception 'Measured stock/FIFO cost mismatch'; end if;
 before_stock:=45;
 begin perform public.confirm_qb_warehouse_purchase_draft(receipt); exception when others then null; end;
 if (select stock_current from products where id=product)<>before_stock then raise exception 'Duplicate stock'; end if;
 box:=public.save_qb_product_presentation(product,null,null,'Caja QA reunión','CAJA',22.5,true,false,false,true);
 select id into strict allowed from qb_product_allowed_units where presentation_id=box and usage_context='recepcion';
 purchase:=base||jsonb_build_object('p_source_kind','product_presentation','p_source_label','CAJA','p_allowed_unit_id',allowed,
 'p_product_presentation_id',box,'p_base_quantity',45,'p_conversion_factor',22.5,'p_unit_cost',270,'p_total_cost',540);
 receipt:=public.create_qb_measured_warehouse_purchase_draft(purchase,44.6,kg);
 select * into strict line from qb_merchandise_receipt_lines where receipt_id=receipt;
 if line.base_quantity<>44.6 or line.total_cost<>540 or line.reference_price<>round(540::numeric/44.6*11.25,8) then raise exception 'Fixed estimate overrode measured weight: %',row_to_json(line); end if;
 -- Changing cost must preserve measured quantity; a manual price remains manual.
 perform public.update_qb_warehouse_purchase_draft(line.id,line.updated_at,2,300,allowed,null,arroba,148,'manual','QA manual',44.6,kg);
 select * into strict line from qb_merchandise_receipt_lines where id=line.id;
 if line.reference_price<>148 or line.reference_price_origin<>'manual' or line.base_quantity<>44.6 or line.total_cost<>600 then raise exception 'Manual reference overwritten'; end if;
 begin
  perform public.update_qb_warehouse_purchase_draft(line.id,line.updated_at-interval '1 second',2,300,allowed,null,arroba,148,'manual','QA stale',44.6,kg);
  raise exception 'Stale update accepted';
 exception when others then if sqlerrm='Stale update accepted' then raise; end if; end;
 perform public.confirm_qb_warehouse_purchase_draft(receipt);
 select * into strict line from qb_merchandise_receipt_lines where receipt_id=receipt;
 perform public.rectify_qb_confirmed_warehouse_purchase(line.id,line.updated_at,product,2,300,allowed,null,
  arroba,1,'calculated','QA medida corregida',44,kg,'Corrección física sintética con auditoría QA.',gen_random_uuid());
 select * into strict line from qb_merchandise_receipt_lines where receipt_id=receipt;
 if line.reference_price<>round(600::numeric/44*11.25,8) or line.base_quantity<>44 then raise exception 'Audited fixed-box correction ignored measured weight'; end if;
 if not exists(select 1 from qb_warehouse_purchase_rectifications where line_id=line.id and (previous_snapshot->>'reference_price')::numeric=148)
 then raise exception 'Audited correction lost original manual reference'; end if;
 receipt:=public.create_qb_measured_warehouse_purchase_draft(base,100,lb);
 select * into strict line from qb_merchandise_receipt_lines where receipt_id=receipt;
 if line.base_quantity<>45.3592 then raise exception 'Libra normalization mismatch'; end if;
 receipt:=public.create_qb_measured_warehouse_purchase_draft(base||jsonb_build_object('p_source_label','UNIDAD','p_source_quantity',5,'p_unit_cost',10,'p_total_cost',50),2,lb);
 select * into strict line from qb_merchandise_receipt_lines where receipt_id=receipt;
 if line.base_quantity<>0.907184 or line.reference_price<>round(50::numeric/0.907184*11.25,8) then raise exception 'Five commercial units / two pounds with mass inventory mismatch'; end if;
 insert into qb_unit_dimensions(code,name,base_unit_code) values('qa_count_meeting','Conteo QA','qa_unit_meeting') returning id into dim;
 insert into qb_units(dimension_id,code,name,symbol,conversion_factor_to_base,is_base) values(dim,'qa_unit_meeting','Unidad QA','UNIDAD',1,true) returning id into unit_id;
 insert into products(id,name,stock_current,stock_minimum,purchase_price,sale_price) values(counted,'QA inventario UNIDAD',5,0,0,0);
 insert into qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,is_qb_active)
 values(counted,unit_id,unit_id,unit_id,unit_id,true);
 select count(*) into before_count from qb_merchandise_receipts;
 begin
  perform public.create_qb_measured_warehouse_purchase_draft(base||jsonb_build_object('p_product_id',counted,'p_base_unit_id',unit_id,'p_base_unit_symbol','UNIDAD','p_dimension_code','qa_count_meeting','p_reference_unit_id',null,'p_reference_price',null,'p_reference_price_origin',null),45,kg);
  raise exception 'Count inventory accepted kilograms';
 exception when others then if sqlerrm='Count inventory accepted kilograms' then raise; end if; end;
 if (select count(*) from qb_merchandise_receipts)<>before_count or (select stock_current from products where id=counted)<>5 then raise exception 'Atomic rejection left purchase/stock changes'; end if;
 -- Count balance plus documentary weight: the physical/FIFO unit stays UNIDAD.
 receipt:=public.create_qb_measured_warehouse_purchase_draft(base||jsonb_build_object(
  'p_product_id',counted,'p_base_unit_id',unit_id,'p_base_unit_symbol','UNIDAD','p_dimension_code','qa_count_meeting',
  'p_reference_unit_id',null,'p_reference_price',null,'p_reference_price_origin',null,
  'p_observed_weight_value',2,'p_observed_weight_unit_id',lb),5,unit_id);
 select * into strict line from qb_merchandise_receipt_lines where receipt_id=receipt;
 if not exists(select 1 from public.get_qb_purchase_documented_weights(array[line.id])
  where weight_value=2 and weight_kilograms=0.907184 and weight_unit_symbol='LIBRA') then raise exception 'Documentary weight was not persisted'; end if;
 perform public.update_qb_warehouse_purchase_draft(line.id,line.updated_at,2,250,null,'SACO',null,null,null,'QA count update',5,unit_id);
 if not exists(select 1 from public.get_qb_purchase_documented_weights(array[line.id]) where weight_kilograms=0.907184) then raise exception 'Cost edit overwrote documentary weight'; end if;
 perform public.confirm_qb_warehouse_purchase_draft(receipt);
 if (select stock_current from products where id=counted)<>10 or not exists(select 1 from inventory_lots where product_id=counted and unit_cost=100 and remaining_quantity=5) then raise exception 'Documentary weight changed count stock/FIFO'; end if;
 if not exists(select 1 from audit_logs where action='document_qb_purchase_weight' and entity_id=line.id) then raise exception 'Documentary measurement has no audit record'; end if;
 if has_function_privilege('anon','public.create_qb_measured_warehouse_purchase_draft(jsonb,numeric,uuid)','execute') or has_function_privilege('anon','public.get_qb_purchase_documented_weights(uuid[])','execute') then raise exception 'Anonymous RPC grant'; end if;
 raise notice 'PASS SACO/KG, fixed box measured override, independent total, cost/FIFO, LIBRA, manual preservation, conflict, atomic count/mass rejection and reconfirmation';
end $$;
rollback;
