-- Synthetic QA only. Caller must explicitly verify the local database endpoint.
do $$
declare v_date date; actor uuid; customer uuid; location uuid; product uuid; base uuid; source uuid; option uuid; box uuid; tomate uuid; itemsa jsonb:='[]'; itemsb jsonb:='[]'; r record;
begin
 select greatest(current_date,coalesce(max(operational_date),current_date))+1 into v_date from qb_orders;
 select id into strict actor from profiles where role in ('admin','administrador') and is_active limit 1;perform set_config('request.jwt.claim.sub',actor::text,true);
 for r in select * from(values ('NARANJA','unidad','unidad',10,5,130,'#FFCC80'),('PAPA HOLANDESA MEDIANA','kg','arroba',2,0,100,'#FFF9C4'),('PIMENTÓN ROJO','unidad','unidad',0,7,0,'#FFCCBC'),('TOMATE','kg','kg',5,0,45,'#FFABAB')) s(name,base,source,a,b,stock,color) loop
 select id into strict base from qb_units where code=r.base;select id into strict source from qb_units where code=r.source;
 insert into products(name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable,controls_actual_weight,matrix_color) values(r.name,r.stock,0,0,100,true,true,r.base='kg',r.color) returning id into product;
 insert into qb_product_unit_settings(product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,base_sale_price,is_qb_active,is_visible_in_qb_catalog) values(product,base,base,base,base,100,true,true);
 select id into option from qb_product_allowed_units where product_id=product and unit_id=source and usage_context='pedido';
 if option is null then insert into qb_product_allowed_units(product_id,unit_id,usage_context,is_active) values(product,source,'pedido',true) returning id into option;end if;
 if r.a>0 then itemsa:=itemsa||jsonb_build_array(jsonb_build_object('product_id',product,'allowed_unit_id',option,'quantity',r.a));end if;
 if r.b>0 then itemsb:=itemsb||jsonb_build_array(jsonb_build_object('product_id',product,'allowed_unit_id',option,'quantity',r.b));end if;
 if r.name='TOMATE' then box:=private.remember_qb_commercial_unit(product,'CAJA',true);itemsb:=itemsb||jsonb_build_array(jsonb_build_object('product_id',product,'allowed_unit_id',box,'quantity',2));end if;
 end loop;
 for r in select * from(values ('QA CLIENTE A',itemsa),('QA CLIENTE B',itemsb)) s(name,items) loop
 customer:=gen_random_uuid();location:=gen_random_uuid();
 insert into auth.users(id,email) values(customer,'provision-'||customer||'@qa.invalid');
 insert into customer_accounts(id,email,full_name,business_name,responsible_name) values(customer,'provision-'||customer||'@qa.invalid',r.name,r.name,'QA');
 insert into qb_customer_locations(id,customer_account_id,address) values(location,customer,'Dirección sintética');
 perform create_qb_internal_catalog_order('registered',customer,location,null,null,null,null,null,null,null,'QA comercial',r.items,gen_random_uuid()::text);
 update qb_orders set operational_date=v_date where customer_account_id=customer;
 end loop;
end $$;
