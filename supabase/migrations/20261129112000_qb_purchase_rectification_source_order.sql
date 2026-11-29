-- A confirmed purchase may be rectified more than once. The rectification RPC
-- selects the current FIFO source by receipt-movement time; transaction_timestamp
-- is identical for all statements in one transaction, so stamp replacement
-- movements with wall-clock time to keep that selection deterministic.
create or replace function public.stamp_qb_purchase_rectification_source_time()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
begin
  if new.movement_role = 'purchase_rectification'
    and new.purchase_rectification_id is not null then
    new.created_at := clock_timestamp();
  end if;
  return new;
end;
$$;

drop trigger if exists stamp_qb_purchase_rectification_source_time
  on public.qb_merchandise_receipt_movements;
create trigger stamp_qb_purchase_rectification_source_time
  before insert on public.qb_merchandise_receipt_movements
  for each row execute function public.stamp_qb_purchase_rectification_source_time();

revoke all on function public.stamp_qb_purchase_rectification_source_time()
  from public, anon, authenticated;
