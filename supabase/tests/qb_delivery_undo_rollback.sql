-- QA-only contract for audited delivery reversal. All synthetic records roll back.
\set ON_ERROR_STOP on
begin;

do $$
declare
  v_admin uuid;
  v_customer uuid := extensions.gen_random_uuid();
  v_location uuid := extensions.gen_random_uuid();
begin
  select id into strict v_admin from public.profiles
   where role in ('admin','administrador') and is_active order by id limit 1;
  insert into auth.users(id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values(v_customer,'authenticated','authenticated','qb-undo-'||v_customer::text||'@example.test','',now(),
    '{"provider":"email","providers":["email"]}'::jsonb,'{}'::jsonb,now(),now());
  insert into public.customer_accounts(id,email,full_name,business_name,responsible_name,phone,is_active)
  values(v_customer,'qb-undo-'||v_customer::text||'@example.test','QA Undo','QA Undo','QA Undo','+59170000001',true);
  insert into public.qb_customer_locations(id,customer_account_id,label,address,is_primary,is_active)
  values(v_location,v_customer,'QA Undo','QA local',true,true);
  perform set_config('request.jwt.claim.sub',v_admin::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',v_admin,'role','authenticated')::text,true);
end;
$$;

create function pg_temp.receive_product(p_product_id uuid,p_allowed_unit_id uuid,p_base_unit_id uuid,p_quantity numeric,p_cost numeric)
returns uuid language plpgsql as $$
declare
  v_receipt uuid;
  v_line uuid;
begin
  v_receipt:=public.create_qb_warehouse_purchase_draft(
    current_date,p_product_id,p_allowed_unit_id,'universal_unit',p_base_unit_id,null,'KG',
    p_quantity,p_base_unit_id,'KG',p_quantity,1,p_cost,p_cost*p_quantity,
    p_base_unit_id,p_cost,'manual',null,'peso','{}'::jsonb
  );
  select id into strict v_line from public.qb_merchandise_receipt_lines where receipt_id=v_receipt;
  perform public.set_warehouse_purchase_actual_quantity(v_line,p_quantity);
  perform public.confirm_qb_warehouse_purchase_draft(v_receipt);
  return v_receipt;
end;
$$;

create function pg_temp.create_undo_delivery(p_initial_stock numeric,p_delivered numeric)
returns jsonb language plpgsql as $$
declare
  v_actor uuid:=auth.uid();
  v_customer uuid;
  v_location uuid;
  v_unit uuid;
  v_product uuid:=extensions.gen_random_uuid();
  v_order_unit uuid;
  v_purchase_unit uuid;
  v_order uuid;
  v_item uuid;
  v_reference text;
  v_result text;
  v_stamp timestamptz;
begin
  select id into strict v_customer from public.customer_accounts
   where email like 'qb-undo-%@example.test' and is_active order by created_at desc limit 1;
  select id into strict v_location from public.qb_customer_locations
   where customer_account_id=v_customer and is_active order by created_at limit 1;
  select u.id into strict v_unit from public.qb_units u join public.qb_unit_dimensions d on d.id=u.dimension_id
   where lower(u.code)='kg' and u.symbol='KG' and u.is_base and u.is_active and d.code='peso' limit 1;

  insert into public.products(id,name,stock_current,stock_minimum,purchase_price,sale_price,is_active,is_sellable)
  values(v_product,'QA DESHACER '||substr(replace(v_product::text,'-',''),1,10),0,0,0,10,true,true);
  insert into public.qb_product_unit_settings(
    product_id,base_unit_id,inventory_unit_id,base_inventory_unit_id,base_price_unit_id,
    base_sale_price,is_visible_in_qb_catalog,is_qb_active,is_classifiable,classification_mode,created_by,updated_by
  ) values(v_product,v_unit,v_unit,v_unit,v_unit,10,true,true,false,'none',v_actor,v_actor);
  select id into v_order_unit from public.qb_product_allowed_units
   where product_id=v_product and usage_context='pedido' and unit_id=v_unit and is_active limit 1;
  if v_order_unit is null then
    insert into public.qb_product_allowed_units(product_id,usage_context,unit_id,is_default,quantity_step,min_quantity,is_active,created_by,updated_by)
    values(v_product,'pedido',v_unit,true,1,1,true,v_actor,v_actor) returning id into v_order_unit;
  end if;
  select id into v_purchase_unit from public.qb_product_allowed_units
   where product_id=v_product and usage_context='recepcion' and unit_id=v_unit and is_active limit 1;
  if v_purchase_unit is null then
    insert into public.qb_product_allowed_units(product_id,usage_context,unit_id,is_default,quantity_step,min_quantity,is_active,created_by,updated_by)
    values(v_product,'recepcion',v_unit,true,1,0.001,true,v_actor,v_actor) returning id into v_purchase_unit;
  end if;

  if p_initial_stock>0 then
    perform pg_temp.receive_product(v_product,v_purchase_unit,v_unit,p_initial_stock,14);
  end if;
  select created_order_id,order_reference,result_code into strict v_order,v_reference,v_result
    from public.create_qb_internal_catalog_order(
      'registered',v_customer,v_location,null,null,null,null,null,null,null,
      'QB undo QA fixture',jsonb_build_array(jsonb_build_object(
        'product_id',v_product,'allowed_unit_id',v_order_unit,'quantity',p_delivered,'notes','undo fixture'
      )),extensions.gen_random_uuid()::text
    );
  if v_result<>'created' then raise exception 'No se creó el pedido fixture: %',v_result; end if;
  select id into strict v_item from public.qb_order_items where order_id=v_order;
  perform public.save_qb_matrix_preparation_with_check_reset(
    v_item,0,p_delivered,true,null,null,null,false,'original','',0,0,0,false,false,false,
    'undo-prep-'||replace(extensions.gen_random_uuid()::text,'-','')
  );
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  perform public.finalize_qb_matrix_preparation(v_order,v_stamp,
    'undo-finalize-'||replace(extensions.gen_random_uuid()::text,'-',''));
  perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(
    v_item,0,0,p_delivered,true,null,null,null,false,'original','',0,0,0,0,false,
    'undo-line-'||replace(extensions.gen_random_uuid()::text,'-','')
  );
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  perform public.confirm_qb_matrix_delivery(v_order,v_stamp,
    'undo-confirm-'||replace(extensions.gen_random_uuid()::text,'-',''));
  return jsonb_build_object('product_id',v_product,'order_id',v_order,'item_id',v_item,
    'order_unit_id',v_order_unit,'purchase_unit_id',v_purchase_unit,'reference',v_reference);
end;
$$;

create function pg_temp.create_delivery_for_product(p_product_id uuid,p_allowed_unit_id uuid,p_delivered numeric)
returns jsonb language plpgsql as $$
declare
  v_actor uuid:=auth.uid();
  v_customer uuid;
  v_location uuid;
  v_order uuid;
  v_item uuid;
  v_reference text;
  v_result text;
  v_stamp timestamptz;
begin
  select id into strict v_customer from public.customer_accounts
   where email like 'qb-undo-%@example.test' and is_active order by created_at desc limit 1;
  select id into strict v_location from public.qb_customer_locations
   where customer_account_id=v_customer and is_active order by created_at limit 1;
  select created_order_id,order_reference,result_code into strict v_order,v_reference,v_result
    from public.create_qb_internal_catalog_order(
      'registered',v_customer,v_location,null,null,null,null,null,null,null,
      'QB undo later-order QA fixture',jsonb_build_array(jsonb_build_object(
        'product_id',p_product_id,'allowed_unit_id',p_allowed_unit_id,'quantity',p_delivered,'notes','later order fixture'
      )),extensions.gen_random_uuid()::text
    );
  if v_result<>'created' then raise exception 'No se creó el pedido posterior: %',v_result; end if;
  select id into strict v_item from public.qb_order_items where order_id=v_order;
  perform public.save_qb_matrix_preparation_with_check_reset(
    v_item,0,p_delivered,true,null,null,null,false,'original','',0,0,0,false,false,false,
    'later-prep-'||replace(extensions.gen_random_uuid()::text,'-','')
  );
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  perform public.finalize_qb_matrix_preparation(v_order,v_stamp,
    'later-finalize-'||replace(extensions.gen_random_uuid()::text,'-',''));
  perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(
    v_item,0,0,p_delivered,true,null,null,null,false,'original','',0,0,0,0,false,
    'later-line-'||replace(extensions.gen_random_uuid()::text,'-','')
  );
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  perform public.confirm_qb_matrix_delivery(v_order,v_stamp,
    'later-confirm-'||replace(extensions.gen_random_uuid()::text,'-',''));
  return jsonb_build_object('order_id',v_order,'item_id',v_item,'reference',v_reference);
end;
$$;

create function public.qb_test_fail_delivery_undo_audit()
returns trigger language plpgsql as $$
begin
  if new.action='reopen_qb_matrix_delivery' then raise exception 'QA_INDUCED_ROLLBACK'; end if;
  return new;
end;
$$;

do $$
#variable_conflict use_variable
declare
  v_admin uuid:=auth.uid();
  v_nonadmin uuid;
  v_fixture jsonb;
  v_product uuid;
  v_order uuid;
  v_item uuid;
  v_purchase_unit uuid;
  v_unit uuid;
  v_customer uuid;
  v_stamp timestamptz;
  v_reason text:='QA devolución física autorizada';
  v_key text;
  v_receipt uuid;
  v_receipt_before jsonb;
  v_request public.qb_same_day_reconciliation_requests%rowtype;
  v_second_order uuid;
  v_second_item uuid;
  v_second_stamp timestamptz;
  v_version integer;
  v_line_version integer;
  v_denied boolean;
  v_error text;
  v_compensations integer;
  v_stock numeric;
  v_original jsonb;
begin
  if v_admin is null then raise exception 'QA_ADMIN_REQUIRED'; end if;
  select id into strict v_nonadmin from public.profiles where role='inventario' and is_active order by id limit 1;
  select u.id into strict v_unit from public.qb_units u join public.qb_unit_dimensions d on d.id=u.dimension_id
   where lower(u.code)='kg' and u.symbol='KG' and u.is_base and u.is_active and d.code='peso' limit 1;

  -- A: warehouse FIFO debit is compensated with a new entry and return lot.
  v_fixture:=pg_temp.create_undo_delivery(10,5);
  v_product:=(v_fixture->>'product_id')::uuid; v_order:=(v_fixture->>'order_id')::uuid;
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  select to_jsonb(im) into strict v_original from public.qb_order_delivery_movements dm
    join public.inventory_movements im on im.id=dm.inventory_movement_id
   where dm.order_id=v_order and dm.confirmation_version=1;
  if (select stock_current from public.products where id=v_product)<>5 then raise exception 'UNDO_A_SETUP_STOCK'; end if;
  v_key:='undo-a-'||replace(extensions.gen_random_uuid()::text,'-','');
  perform public.reopen_qb_matrix_delivery(v_order,v_stamp,v_reason,v_key);
  if (select stock_current from public.products where id=v_product)<>10
    or (select sum(remaining_quantity) from public.inventory_lots where product_id=v_product)<>10
    or (select count(*) from public.qb_delivery_inventory_compensations c
        join public.qb_delivery_reopen_events e on e.id=c.reopen_event_id where e.order_id=v_order and c.source_kind='warehouse_delivery')<>1
    or (select count(*) from public.inventory_lot_consumptions c join public.qb_order_delivery_movements dm on dm.id=c.delivery_movement_id where dm.order_id=v_order)<>1
    or (select to_jsonb(im) from public.qb_order_delivery_movements dm join public.inventory_movements im on im.id=dm.inventory_movement_id where dm.order_id=v_order and dm.confirmation_version=1) is distinct from v_original
    or (select status from public.qb_order_delivery_confirmations where order_id=v_order)<>'reabierto'
    or (select status from public.qb_orders where id=v_order)<>'preparado'
    or (select count(*) from public.qb_delivery_reopen_events where order_id=v_order)<>1 then
    raise exception 'UNDO_A_COMPENSATION_MISMATCH';
  end if;
  perform public.reopen_qb_matrix_delivery(v_order,v_stamp,v_reason,'undo-a-second-'||replace(extensions.gen_random_uuid()::text,'-',''));
  if (select count(*) from public.qb_delivery_reopen_events where order_id=v_order)<>1
     or (select count(*) from public.qb_delivery_inventory_compensations c join public.qb_delivery_reopen_events e on e.id=c.reopen_event_id where e.order_id=v_order)<>1
  then raise exception 'UNDO_A_SECOND_CALL_NOT_IDEMPOTENT'; end if;
  raise notice 'PASS A: stock/FIFO compensados; movimientos originales intactos; segunda llamada sin duplicados';

  -- Permission gate: inventory-only users cannot invoke delivery undo.
  v_fixture:=pg_temp.create_undo_delivery(10,5);
  v_product:=(v_fixture->>'product_id')::uuid; v_order:=(v_fixture->>'order_id')::uuid;
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  perform set_config('request.jwt.claim.sub',v_nonadmin::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',v_nonadmin,'role','authenticated')::text,true);
  v_denied:=false;
  begin
    perform public.reopen_qb_matrix_delivery(v_order,v_stamp,v_reason,'undo-deny-'||replace(extensions.gen_random_uuid()::text,'-',''));
  exception when insufficient_privilege then v_denied:=true;
  end;
  perform set_config('request.jwt.claim.sub',v_admin::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',v_admin,'role','authenticated')::text,true);
  if not v_denied or (select status from public.qb_order_delivery_confirmations where order_id=v_order)<>'confirmado'
     or (select stock_current from public.products where id=v_product)<>5
     or exists(select 1 from public.qb_delivery_reopen_events where order_id=v_order) then
    raise exception 'UNDO_PERMISSION_GATE_FAILED';
  end if;
  raise notice 'PASS ROLE: usuario inventario rechazado; pedido y stock intactos';

  -- Inject failure after stock compensation but before commit; the RPC call is
  -- a subtransaction and must roll back every compensation and audit row.
  v_fixture:=pg_temp.create_undo_delivery(10,5);
  v_product:=(v_fixture->>'product_id')::uuid; v_order:=(v_fixture->>'order_id')::uuid;
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  execute 'create trigger qb_test_fail_delivery_undo_audit before insert on public.audit_logs for each row execute function public.qb_test_fail_delivery_undo_audit()';
  v_denied:=false;
  begin
    perform public.reopen_qb_matrix_delivery(v_order,v_stamp,v_reason,'undo-rollback-'||replace(extensions.gen_random_uuid()::text,'-',''));
  exception when others then v_denied:=sqlerrm='QA_INDUCED_ROLLBACK';
  end;
  execute 'drop trigger qb_test_fail_delivery_undo_audit on public.audit_logs';
  if not v_denied or (select stock_current from public.products where id=v_product)<>5
     or (select status from public.qb_order_delivery_confirmations where order_id=v_order)<>'confirmado'
     or exists(select 1 from public.qb_delivery_reopen_events where order_id=v_order)
     or (select count(*) from public.inventory_movements im join public.qb_order_delivery_movements dm on dm.inventory_movement_id=im.id where dm.order_id=v_order and im.movement_type='entrada')<>0 then
    raise exception 'UNDO_ROLLBACK_ATOMICITY_FAILED';
  end if;
  raise notice 'PASS ROLLBACK: error in audit insert reverted stock, confirmation and compensations atomically';

  -- B: pending external obligation is cancelled and ignored by a later purchase.
  v_fixture:=pg_temp.create_undo_delivery(0,5);
  v_product:=(v_fixture->>'product_id')::uuid; v_order:=(v_fixture->>'order_id')::uuid;
  v_purchase_unit:=(v_fixture->>'purchase_unit_id')::uuid;
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  select * into strict v_request from public.qb_same_day_reconciliation_requests where order_id=v_order;
  if v_request.status<>'pending' or v_request.pending_quantity<>5 then raise exception 'UNDO_B_SETUP_REQUEST'; end if;
  perform public.reopen_qb_matrix_delivery(v_order,v_stamp,v_reason,'undo-b-'||replace(extensions.gen_random_uuid()::text,'-',''));
  perform pg_temp.receive_product(v_product,v_purchase_unit,v_unit,20,12);
  if (select stock_current from public.products where id=v_product)<>20
    or (select status from public.qb_same_day_reconciliation_requests where id=v_request.id)<>'cancelled'
    or (select reconciled_quantity from public.qb_same_day_reconciliation_requests where id=v_request.id)<>0
    or exists(select 1 from public.qb_same_day_reconciliation_allocations where request_id=v_request.id)
    or (select cancelled_quantity from public.qb_delivery_reconciliation_cancellations where request_id=v_request.id)<>5 then
    raise exception 'UNDO_B_CANCELLED_REQUEST_REUSED';
  end if;
  raise notice 'PASS B: pendiente cancelado; compra posterior quedó disponible y no descontó pedido anulado';

  -- C: partial reconciliation and warehouse debit are both restored exactly.
  v_fixture:=pg_temp.create_undo_delivery(2,5);
  v_product:=(v_fixture->>'product_id')::uuid; v_order:=(v_fixture->>'order_id')::uuid;
  v_purchase_unit:=(v_fixture->>'purchase_unit_id')::uuid;
  perform pg_temp.receive_product(v_product,v_purchase_unit,v_unit,1,9);
  select * into strict v_request from public.qb_same_day_reconciliation_requests where order_id=v_order;
  if v_request.status<>'partial' or v_request.pending_quantity<>3 or v_request.reconciled_quantity<>1 then
    raise exception 'UNDO_C_SETUP_PARTIAL_RECONCILIATION';
  end if;
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  perform public.reopen_qb_matrix_delivery(v_order,v_stamp,v_reason,'undo-c-'||replace(extensions.gen_random_uuid()::text,'-',''));
  if (select stock_current from public.products where id=v_product)<>3
    or (select sum(remaining_quantity) from public.inventory_lots where product_id=v_product)<>3
    or (select status from public.qb_same_day_reconciliation_requests where id=v_request.id)<>'cancelled'
    or (select reconciled_quantity from public.qb_same_day_reconciliation_requests where id=v_request.id)<>1
    or (select cancelled_quantity from public.qb_delivery_reconciliation_cancellations where request_id=v_request.id)<>2
    or (select count(*) from public.qb_delivery_inventory_compensations c join public.qb_delivery_reopen_events e on e.id=c.reopen_event_id where e.order_id=v_order)<>2 then
    raise exception 'UNDO_C_PARTIAL_REVERSAL_MISMATCH';
  end if;
  raise notice 'PASS C: salida de almacén y conciliación parcial compensadas; cantidad restante cancelada';

  -- D: full reconciliation remains reversible after a later order consumes the same product.
  v_fixture:=pg_temp.create_undo_delivery(0,5);
  v_product:=(v_fixture->>'product_id')::uuid; v_order:=(v_fixture->>'order_id')::uuid;
  v_purchase_unit:=(v_fixture->>'purchase_unit_id')::uuid;
  perform pg_temp.receive_product(v_product,v_purchase_unit,v_unit,5,14);
  select * into strict v_request from public.qb_same_day_reconciliation_requests where order_id=v_order;
  if v_request.status<>'reconciled' or v_request.reconciled_quantity<>5 then raise exception 'UNDO_D_SETUP_RECONCILED'; end if;
  perform pg_temp.receive_product(v_product,v_purchase_unit,v_unit,3,17);
  v_fixture:=pg_temp.create_delivery_for_product(v_product,(v_fixture->>'order_unit_id')::uuid,3);
  v_second_order:=(v_fixture->>'order_id')::uuid;
  if (select stock_current from public.products where id=v_product)<>0
    or not exists(select 1 from public.qb_order_delivery_movements dm
      join public.inventory_movements im on im.id=dm.inventory_movement_id
      where dm.order_id=v_second_order and im.quantity=3 and im.movement_type='salida') then
    raise exception 'UNDO_D_LATER_ORDER_DID_NOT_CONSUME_PRODUCT';
  end if;
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  perform public.reopen_qb_matrix_delivery(v_order,v_stamp,v_reason,'undo-d-'||replace(extensions.gen_random_uuid()::text,'-',''));
  if (select stock_current from public.products where id=v_product)<>5
    or (select status from public.qb_same_day_reconciliation_requests where id=v_request.id)<>'cancelled'
    or (select sum(remaining_quantity) from public.inventory_lots where product_id=v_product)<>5
    or (select count(*) from public.qb_delivery_inventory_compensations c join public.qb_delivery_reopen_events e on e.id=c.reopen_event_id where e.order_id=v_order and c.source_kind='reconciliation')<>1 then
    raise exception 'UNDO_D_FULL_REVERSAL_MISMATCH';
  end if;
  raise notice 'PASS D: conciliación completa compensada; lote de retorno FIFO mantiene costo y saldo';

  -- E draft receipt is detached/recalculated; issued receipt is immutable and blocks undo.
  v_fixture:=pg_temp.create_undo_delivery(10,5);
  v_product:=(v_fixture->>'product_id')::uuid; v_order:=(v_fixture->>'order_id')::uuid;
  v_customer:=(select customer_account_id from public.qb_orders where id=v_order);
  v_receipt:=public.create_qb_receipt_draft(v_customer,array[v_order]);
  select to_jsonb(r) into strict v_receipt_before from public.qb_receipts r where id=v_receipt;
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  perform public.reopen_qb_matrix_delivery(v_order,v_stamp,v_reason,'undo-e-draft-'||replace(extensions.gen_random_uuid()::text,'-',''));
  if exists(select 1 from public.qb_receipt_orders where receipt_id=v_receipt and order_id=v_order)
    or exists(select 1 from public.qb_receipts where id=v_receipt and status='emitido') then
    raise exception 'UNDO_E_DRAFT_NOT_DETACHED';
  end if;
  v_fixture:=pg_temp.create_undo_delivery(10,5);
  v_product:=(v_fixture->>'product_id')::uuid; v_order:=(v_fixture->>'order_id')::uuid;
  v_customer:=(select customer_account_id from public.qb_orders where id=v_order);
  v_receipt:=public.create_qb_receipt_draft(v_customer,array[v_order]);
  perform public.emit_qb_receipt(v_receipt);
  select to_jsonb(r) into strict v_receipt_before from public.qb_receipts r where id=v_receipt;
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  v_denied:=false;
  begin
    perform public.reopen_qb_matrix_delivery(v_order,v_stamp,v_reason,'undo-e-issued-'||replace(extensions.gen_random_uuid()::text,'-',''));
  exception when others then
    v_error:=sqlerrm;
    v_denied:=v_error like '%recibo emitido%';
  end;
  if not v_denied or (select to_jsonb(r) from public.qb_receipts r where id=v_receipt) is distinct from v_receipt_before
    or (select stock_current from public.products where id=v_product)<>5
    or (select status from public.qb_order_delivery_confirmations where order_id=v_order)<>'confirmado' then
    raise exception 'UNDO_E_ISSUED_RECEIPT_NOT_PROTECTED: %',coalesce(v_error,'no error');
  end if;
  raise notice 'PASS E: borrador desvinculado; recibo emitido inalterado y protegido';

  -- F: undo, change quantity, reconfirm with a new cycle and replay the same confirmation key.
  v_fixture:=pg_temp.create_undo_delivery(10,5);
  v_product:=(v_fixture->>'product_id')::uuid; v_order:=(v_fixture->>'order_id')::uuid; v_item:=(v_fixture->>'item_id')::uuid;
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  perform public.reopen_qb_matrix_delivery(v_order,v_stamp,v_reason,'undo-f-'||replace(extensions.gen_random_uuid()::text,'-',''));
  select row_version into strict v_line_version from public.qb_order_delivery_items where order_item_id=v_item;
  perform public.save_qb_matrix_delivery_origin_with_weight_snapshot(
    v_item,v_line_version,0,4,true,null,null,null,false,'original','QA ajuste: se entregaron 4 KG de 5 KG preparados.',0,0,0,0,false,
    'undo-f-edit-'||replace(extensions.gen_random_uuid()::text,'-','')
  );
  select updated_at into strict v_stamp from public.qb_orders where id=v_order;
  v_key:='undo-f-reconfirm-'||replace(extensions.gen_random_uuid()::text,'-','');
  perform public.confirm_qb_matrix_delivery(v_order,v_stamp,v_key);
  perform public.confirm_qb_matrix_delivery(v_order,v_stamp,v_key);
  if (select stock_current from public.products where id=v_product)<>6
    or (select confirmation_version from public.qb_order_delivery_confirmations where order_id=v_order)<>2
    or (select count(*) from public.qb_order_delivery_movements where order_id=v_order)<>2
    or (select count(*) from public.qb_order_delivery_movements where order_id=v_order and confirmation_version=2)<>1
    or (select count(*) from public.inventory_movements im join public.qb_order_delivery_movements dm on dm.inventory_movement_id=im.id where dm.order_id=v_order and dm.confirmation_version=2 and im.movement_type='salida')<>1
    or (select sum(remaining_quantity) from public.inventory_lots where product_id=v_product)<>6 then
    raise exception 'UNDO_F_RECONFIRM_MOVEMENT_REUSED_OR_DUPLICATED';
  end if;
  raise notice 'PASS F: segundo ciclo tiene nuevos movimientos; repetición idempotente no duplicó stock/FIFO';
end;
$$;

drop function public.qb_test_fail_delivery_undo_audit();
rollback;
