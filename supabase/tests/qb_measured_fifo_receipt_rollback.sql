-- Isolated QA only. Two differently valued purchases flow through the real RPCs.
begin;
do $$
declare
 actor uuid; kg uuid; product uuid:=gen_random_uuid(); customer uuid:=gen_random_uuid(); location uuid:=gen_random_uuid();
 reception uuid; ordering uuid; purchase uuid; request jsonb; lot record; order_id_new uuid; item uuid; stamp timestamptz;
 receipt uuid; line public.qb_receipt_lines%rowtype; cost numeric;
begin
 select id into strict actor from profiles where role in ('admin','administrador') and is_active limit 1;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 select id into strict kg from qb_units where code='kg' and is_active;
 insert into auth.users(id,email) values(customer,'qa-fifo-meeting-'||customer||'@qa.invalid');
 insert into customer_accounts(id,email,full_name,business_name,responsible_name) values(customer,'qa-fifo-meeting-'||customer||'@qa.invalid','Cliente FIFO QA','Cliente FIFO QA','QA');
 insert into qb_customer_locations(id,customer_account_id,address,is_active) values(location,customer,'QA sintético',true);
 insert into products(id,name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable)
 values(product,'QA compra a recibo FIFO 2 + 3',0,0,0,999,true,true);
 insert into qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,is_qb_active,is_visible_in_qb_catalog,base_sale_price)
 values(product,kg,kg,kg,kg,true,true,20);
 insert into qb_product_allowed_units(product_id,usage_context,unit_id,is_active)
 select product,v.context,kg,true from (values('recepcion'),('pedido')) v(context)
 where not exists(select 1 from qb_product_allowed_units a where a.product_id=product and a.usage_context=v.context and a.unit_id=kg);
 select id into strict reception from qb_product_allowed_units where product_id=product and usage_context='recepcion' and unit_id=kg;
 select id into strict ordering from qb_product_allowed_units where product_id=product and usage_context='pedido' and unit_id=kg;
 for lot in select * from (values(2::numeric,10::numeric),(3::numeric,14::numeric)) v(quantity,price) loop
  request:=jsonb_build_object('p_receipt_date',current_date,'p_product_id',product,'p_allowed_unit_id',reception,
  'p_source_kind','universal_unit','p_source_unit_id',kg,'p_source_label','KG','p_source_quantity',lot.quantity,
  'p_base_unit_id',kg,'p_base_unit_symbol','KG','p_base_quantity',lot.quantity,'p_conversion_factor',1,
  'p_unit_cost',lot.price,'p_total_cost',lot.quantity*lot.price,'p_dimension_code','peso','p_snapshot','{}'::jsonb);
  purchase:=public.create_qb_measured_warehouse_purchase_draft(request,lot.quantity,kg);
  perform public.confirm_qb_warehouse_purchase_draft(purchase);
 end loop;
 if (select stock_current from products where id=product)<>5 then raise exception 'Two purchases did not load exactly 5 KG'; end if;
 select created_order_id into strict order_id_new from public.create_qb_internal_catalog_order(
  'registered',customer,location,null,null,null,null,null,null,null,'QA FIFO completo',
  jsonb_build_array(jsonb_build_object('product_id',product,'allowed_unit_id',ordering,'quantity',5)),gen_random_uuid()::text);
 select id into strict item from qb_order_items where order_id=order_id_new;
 perform public.save_qb_matrix_preparation_item(item,0,5,true,null,gen_random_uuid()::text);
 if (select stock_current from products where id=product)<>5 then raise exception 'Preparation changed stock'; end if;
 select updated_at into stamp from qb_orders where id=order_id_new;
 perform public.finalize_qb_matrix_preparation(order_id_new,stamp,gen_random_uuid()::text);
 perform public.save_qb_matrix_delivery_origin_with_unit(item,0,0,5,true,null,'original','QA',5,0,0,0,true,gen_random_uuid()::text);
 select updated_at into stamp from qb_orders where id=order_id_new;
 perform public.confirm_qb_matrix_delivery(order_id_new,stamp,gen_random_uuid()::text);
 receipt:=public.create_qb_receipt_line_draft(customer,array[order_id_new]);
 select * into strict line from qb_receipt_lines where receipt_id=receipt;
 if line.cost_base_unit_snapshot<>12.4 or line.cost_source<>'fifo' then raise exception 'Real multi-lot FIFO rate was not 12.40/KG: %',row_to_json(line); end if;
 perform public.set_qb_receipt_line_pricing(receipt,jsonb_build_array(jsonb_build_object('line_id',line.id,'cost_base_unit',12.4,
  'distance_factor_percent',10,'exigency_factor_percent',0,'weather_factor_percent',0,'extraordinary_factor_percent',0)));
 select * into strict line from qb_receipt_lines where receipt_id=receipt;
 if line.cost_total_precise<>62 or line.sale_total_precise<>68.2 or line.profit_total_precise<>6.2 then raise exception 'Cost/sale/profit persistence mismatch'; end if;
 select sum(c.quantity_consumed*l.unit_cost) into cost from inventory_lot_consumptions c join inventory_lots l on l.id=c.lot_id where l.product_id=product;
 if cost<>62 or (select count(*) from inventory_lots where product_id=product)<>2 or (select stock_current from products where id=product)<>0 then raise exception 'FIFO cost or stock mismatch'; end if;
 perform public.emit_qb_receipt(receipt);
 if (select sum(remaining_quantity) from inventory_lots where product_id=product)<>0 then raise exception 'Issuing receipt changed FIFO'; end if;
 raise notice 'PASS complete RPC flow: 2 KG x Bs 10 + 3 KG x Bs 14 = Bs 62; FIFO Bs 12.40/KG, reference Bs 139.50/ARROBA, sale Bs 68.20, profit Bs 6.20';
end $$;
rollback;
