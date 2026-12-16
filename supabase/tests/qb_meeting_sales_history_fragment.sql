
-- Appended inside qb_fifo_oldest_lot_rollback.sql's transaction by the QA runner.
do $$
declare
 customer uuid := '00000000-0000-4000-8000-00000000c101';
 product uuid := '00000000-0000-4000-8000-00000000c001';
 current_receipt uuid; current_line uuid; prior uuid; other_customer uuid:=gen_random_uuid();
 other_location uuid:=gen_random_uuid(); order_id_new uuid; link uuid; n int; actual record;
 stock_before numeric; lots_before numeric;
begin
 select stock_current into stock_before from products where id=product;
 select sum(remaining_quantity) into lots_before from inventory_lots where product_id=product;
 current_receipt:=public.create_qb_receipt_line_draft(customer,array['00000000-0000-4000-8000-00000000e101'::uuid]);
 select id into strict current_line from qb_receipt_lines where receipt_id=current_receipt;
 perform public.set_qb_receipt_line_pricing(current_receipt,jsonb_build_array(jsonb_build_object('line_id',current_line,
 'cost_base_unit','5.5','distance_factor_percent','10','exigency_factor_percent','0','weather_factor_percent','0','extraordinary_factor_percent','0','notes','QA calculo')));
 -- Full purchase -> two FIFO lots -> preparation -> delivery -> persisted draft receipt.
 if not exists(select 1 from qb_receipt_lines where id=current_line and cost_total_precise=49.5 and sale_total_precise=54.45) then
 raise exception 'Persisted receipt does not match physical FIFO calculation'; end if;
 insert into auth.users(id,email) values(other_customer,'other-sale@example.invalid');
 insert into customer_accounts(id,email,full_name,business_name,responsible_name) values(other_customer,'other-sale@example.invalid','Other QA','Other QA','Other QA');
 insert into qb_customer_locations(id,customer_account_id,address) values(other_location,other_customer,'QA other');
 -- Historical fixture creation uses real tables and all constraints/triggers. No trigger is disabled.
 for n in 1..4 loop
  order_id_new:=gen_random_uuid();
  insert into qb_orders(id,public_reference,customer_account_id,customer_location_id,status,idempotency_key)
   values(order_id_new,'HISTORY-QA-'||n,case when n=3 then other_customer else customer end,case when n=3 then other_location else '00000000-0000-4000-8000-00000000c102'::uuid end,'entregado_pendiente_recibo',gen_random_uuid());
  prior:=gen_random_uuid();
  insert into qb_receipts(id,receipt_number,customer_account_id,status,pricing_mode)
   values(prior,'HISTORY-QA-'||n,case when n=3 then other_customer else customer end,'borrador','legacy');
  insert into qb_receipt_orders(receipt_id,order_id,customer_account_id,inclusion_status)
   values(prior,order_id_new,case when n=3 then other_customer else customer end,'emitido') returning id into link;
  insert into qb_receipt_lines(receipt_id,receipt_order_id,order_id,preparation_item_id,product_id,product_name_snapshot,
   delivered_base_quantity,base_unit_id,base_unit_symbol,visible_unit_label,final_unit_price,line_total,
   commercial_quantity_snapshot,commercial_unit_label_snapshot,commercial_conversion_factor_snapshot)
  values(prior,link,order_id_new,'00000000-0000-4000-8000-00000000f102',product,'QA papa',45,
   '00000000-0000-4000-8000-00000000b001','KG','CAJA',10,case when n=2 then 480 else 999 end,2,'CAJA',22.5);
  if n<4 then update qb_receipts set status='emitido',issued_at=now() - (4-n)*interval '1 day' where id=prior; end if;
 end loop;
 select * into strict actual from public.get_qb_previous_customer_sales(array[current_receipt]) where line_id=current_line;
 if actual.previous_sale_price<>240 or actual.previous_sale_unit<>'CAJA' or actual.previous_receipt_number<>'HISTORY-QA-2' then
 raise exception 'Wrong previous customer sale: %',row_to_json(actual); end if;
 -- Query must not change costs, receipts, stock or lot balances.
 perform * from public.get_qb_previous_customer_sales(array[current_receipt]);
 if (select stock_current from products where id=product)<>stock_before or
 (select sum(remaining_quantity) from inventory_lots where product_id=product)<>lots_before then raise exception 'Read changed inventory'; end if;
 perform set_config('request.jwt.claim.sub','00000000-0000-4000-8000-00000000a002',true);
 begin
 perform * from public.get_qb_previous_customer_sales(array[current_receipt]);
 raise exception 'Unauthorized sales history exposed';
 exception when insufficient_privilege then null; end;
 update profiles set role='supervisor' where id='00000000-0000-4000-8000-00000000a002';
 if exists(select 1 from public.get_qb_previous_customer_sales(array[current_receipt])) then raise exception 'Unassigned supervisor saw customer history'; end if;
 perform set_config('request.jwt.claim.sub','',true);
 begin
 perform * from public.get_qb_previous_customer_sales(array[current_receipt]);
 raise exception 'Anonymous sales history exposed';
 exception when insufficient_privilege then null; end;
 perform set_config('request.jwt.claim.sub','00000000-0000-4000-8000-00000000a001',true);
 if current_setting('qb.qa.keep_draft',true) is distinct from 'on' then
  perform public.emit_qb_receipt(current_receipt);
  begin
   update qb_receipt_lines set line_total=1 where id=current_line;
   raise exception 'Issued receipt mutation accepted';
  exception when others then
   if sqlerrm='Issued receipt mutation accepted' then raise; end if;
  end;
 end if;
 raise notice 'PASS full FIFO receipt, persistence, last issued sale, original CAJA rate, customer isolation, draft exclusion, permissions and read-only balances';
end $$;
