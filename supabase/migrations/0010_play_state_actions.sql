-- 0010: Google Play notifications know the real end date. 'set_expiry' replaces the app's estimate; 'force_expired' ends a
-- subscription even when the stored (estimated) end date is later.

create or replace function public.analytics_set_subscription_state(
  p_app uuid, p_env text, p_original_txn text, p_action text, p_expires timestamptz default null
) returns boolean
language plpgsql security definer set search_path = public
as $$
declare v_n integer;
begin
  if p_action = 'expired' then
    -- ignore if a later renewal is already known
    update analytics_subscriptions set status = 'expired', expired_at = now(), updated_at = now(),
           expires_at = coalesce(p_expires, expires_at)
     where app_id = p_app and environment = p_env and original_transaction_id = p_original_txn
       and status in ('active', 'trial') and (p_expires is null or expires_at is null or p_expires >= expires_at);
  elsif p_action = 'auto_renew_on' then
    update analytics_subscriptions set auto_renew = true, cancelled_at = null, updated_at = now()
     where app_id = p_app and environment = p_env and original_transaction_id = p_original_txn;
  elsif p_action = 'auto_renew_off' then
    update analytics_subscriptions set auto_renew = false, cancelled_at = coalesce(cancelled_at, now()), updated_at = now()
     where app_id = p_app and environment = p_env and original_transaction_id = p_original_txn;
  elsif p_action = 'extend' then
    update analytics_subscriptions set expires_at = greatest(expires_at, p_expires), updated_at = now()
     where app_id = p_app and environment = p_env and original_transaction_id = p_original_txn;
  elsif p_action = 'reactivate' then   -- e.g. refund reversed
    update analytics_subscriptions set status = 'active', expired_at = null, updated_at = now()
     where app_id = p_app and environment = p_env and original_transaction_id = p_original_txn and status = 'refunded';
  elsif p_action = 'set_expiry' then   -- Google Play: the real end date replaces the app's estimate (may move backwards)
    update analytics_subscriptions set expires_at = p_expires, updated_at = now()
     where app_id = p_app and environment = p_env and original_transaction_id = p_original_txn and p_expires is not null
       and status in ('active', 'trial', 'expired');
  elsif p_action = 'force_expired' then   -- Google Play: authoritative end, whatever date the app estimated before
    update analytics_subscriptions set status = 'expired', expired_at = coalesce(expired_at, now()), updated_at = now(),
           expires_at = coalesce(p_expires, expires_at)
     where app_id = p_app and environment = p_env and original_transaction_id = p_original_txn and status in ('active', 'trial');
  else
    return false;
  end if;
  get diagnostics v_n = row_count;
  return v_n > 0;
end $$;
revoke all on function public.analytics_set_subscription_state(uuid, text, text, text, timestamptz) from public, anon, authenticated;
grant execute on function public.analytics_set_subscription_state(uuid, text, text, text, timestamptz) to service_role;
