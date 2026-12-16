begin;

create index if not exists qb_receipts_customer_issued_reference_idx
 on public.qb_receipts(customer_account_id,issued_at desc,id) where status='emitido';

-- Read-only sales history. It does not consult purchases, cost rules or FIFO.
create or replace function public.get_qb_previous_customer_sales(p_receipts uuid[])
returns table(line_id uuid, previous_receipt_number text, previous_issued_at timestamptz,
 previous_sale_price numeric, previous_sale_unit text)
language plpgsql stable security definer set search_path=pg_catalog as $$
begin
 if auth.uid() is null or not coalesce(public.current_user_role() in ('admin','administrador','supervisor'),false) then
  raise exception 'No tienes permiso para consultar precios anteriores.' using errcode='42501';
 end if;
 if cardinality(p_receipts)>2000 then raise exception 'Consulta demasiados recibos.'; end if;
 return query
 select current_line.id, previous.receipt_number, previous.issued_at,
   previous.actual_rate, previous.unit_label
 from public.qb_receipt_lines current_line
 join public.qb_receipts current_receipt on current_receipt.id=current_line.receipt_id
 left join lateral (
  select prior.receipt_number,prior.issued_at,
   case when old.commercial_quantity_snapshot>0 and nullif(old.commercial_unit_label_snapshot,'') is not null
     then round(coalesce(old.sale_total_precise,old.line_total)/old.commercial_quantity_snapshot,8)
     when old.delivered_base_quantity>0 then round(coalesce(old.sale_total_precise,old.line_total)/old.delivered_base_quantity,8)
   end as actual_rate,
   case when old.commercial_quantity_snapshot>0 and nullif(old.commercial_unit_label_snapshot,'') is not null
     then coalesce(nullif(old.commercial_tariff_unit_snapshot,''),old.commercial_unit_label_snapshot)
     else old.base_unit_symbol end as unit_label
  from public.qb_receipts prior
  join public.qb_receipt_lines old on old.receipt_id=prior.id and old.product_id=current_line.product_id
  where prior.customer_account_id=current_receipt.customer_account_id
   and private.qb_can_read_supervisor_receipt(prior.id)
   and prior.status='emitido' and prior.id<>current_receipt.id
   and (current_receipt.status<>'emitido' or coalesce(prior.issued_at,prior.created_at)<coalesce(current_receipt.issued_at,current_receipt.created_at))
   and coalesce(old.sale_total_precise,old.line_total)>0
  order by coalesce(prior.issued_at,prior.created_at) desc,prior.id desc,
    (old.commercial_unit_label_snapshot is not distinct from current_line.commercial_unit_label_snapshot) desc,
    old.created_at desc,old.id desc
  limit 1
 ) previous on true
 where current_receipt.id=any(p_receipts)
   and private.qb_can_read_supervisor_receipt(current_receipt.id)
 order by current_line.id;
end;
$$;
revoke all on function public.get_qb_previous_customer_sales(uuid[]) from public,anon;
grant execute on function public.get_qb_previous_customer_sales(uuid[]) to authenticated;
commit;
