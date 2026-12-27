-- 0007: App Store Server Notifications. Each app declares its bundle id so a signed notification from some
-- other app can never be accepted for it; status-only changes (expired, auto-renew back on, extended) are one function.

alter table public.analytics_apps add column bundle_id text;
update public.analytics_apps set bundle_id = 'com.gheorghe.palaroid' where name = 'Memories' and bundle_id is null;
update public.analytics_apps set bundle_id = 'com.gheorghe.pagefold' where name = 'Pagefold' and bundle_id is null;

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
  else
    return false;
  end if;
  get diagnostics v_n = row_count;
  return v_n > 0;
end $$;
revoke all on function public.analytics_set_subscription_state(uuid, text, text, text, timestamptz) from public, anon, authenticated;
grant execute on function public.analytics_set_subscription_state(uuid, text, text, text, timestamptz) to service_role;
