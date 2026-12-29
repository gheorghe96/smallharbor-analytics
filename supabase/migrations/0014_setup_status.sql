-- 0014: per-app setup checklist. Adds the notification source (apple | play) and one read-only status function the
-- dashboard's "Setup checklist" tab calls. The function is security invoker, so row level security still applies.

alter table public.analytics_notifications add column if not exists source text check (source in ('apple', 'play'));
-- Existing rows: Play notification types are SUBSCRIPTION_*, VOIDED_PURCHASE, ONE_TIME_PRODUCT and OTHER. Apple's TEST is
-- ambiguous with Play's, so it stays null (the checklist then treats it as unknown, never as proof).
update public.analytics_notifications set source = 'play'
  where source is null and (notification_type like 'SUBSCRIPTION\_%' or notification_type in ('VOIDED_PURCHASE', 'ONE_TIME_PRODUCT', 'OTHER'));
update public.analytics_notifications set source = 'apple'
  where source is null and notification_type is not null and notification_type <> 'TEST';

drop function if exists public.analytics_log_notification(uuid, text, text, text, text, text, text, text, uuid, text, text);
create or replace function public.analytics_log_notification(
  p_app uuid, p_env text, p_uuid text, p_type text, p_subtype text, p_product text, p_original_txn text,
  p_txn text, p_user uuid, p_result text, p_detail text default null, p_source text default null
) returns void
language plpgsql security definer set search_path = public
as $$
begin
  if p_result in ('rejected', 'error') and
     (select count(*) from analytics_notifications where app_id = p_app and result in ('rejected','error')
        and created_at > now() - interval '1 hour') >= 50 then
    return;
  end if;
  insert into analytics_notifications (app_id, environment, notification_uuid, notification_type, subtype, product_id,
                                       original_transaction_id, transaction_id, user_id, result, detail, source)
  values (p_app, case when p_env in ('debug','release') then p_env end, left(p_uuid, 64), left(p_type, 64), left(p_subtype, 64),
          left(p_product, 128), left(p_original_txn, 128), left(p_txn, 128), p_user, p_result, left(p_detail, 300),
          case when p_source in ('apple', 'play') then p_source end)
  on conflict (app_id, notification_uuid) where notification_uuid is not null do update
    set attempts = analytics_notifications.attempts + 1, result = excluded.result, detail = excluded.detail, updated_at = now();
end $$;
revoke all on function public.analytics_log_notification(uuid, text, text, text, text, text, text, text, uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.analytics_log_notification(uuid, text, text, text, text, text, text, text, uuid, text, text, text) to service_role;

-- One row of facts; the dashboard turns them into checklist items. Counts only, no user data.
create or replace function public.analytics_setup_status(p_app uuid)
returns table (
  bundle_id text, package_name text,
  entitlements integer, apple_products integer, google_products integer, unmapped_products integer,
  current_offering text, current_packages integer,
  events_total bigint, last_event_at timestamptz, last_event_env text,
  started_events bigint, purchase_events bigint, last_purchase_event_at timestamptz,
  subscriptions bigint, release_subscriptions bigint,
  apple_notes bigint, apple_last timestamptz, apple_failed_24h bigint,
  play_notes bigint, play_last timestamptz, play_failed_24h bigint
)
language sql stable security invoker set search_path = public
as $$
  select
    a.bundle_id, a.package_name,
    (select count(*)::int from analytics_entitlements e where e.app_id = a.id),
    (select count(*)::int from analytics_products p where p.app_id = a.id and p.store = 'apple'),
    (select count(*)::int from analytics_products p where p.app_id = a.id and p.store = 'google'),
    (select count(*)::int from analytics_products p where p.app_id = a.id
       and not exists (select 1 from analytics_product_entitlements pe where pe.product_id = p.id)),
    (select o.key from analytics_offerings o where o.app_id = a.id and o.is_current),
    (select count(*)::int from analytics_offerings o join analytics_packages k on k.offering_id = o.id where o.app_id = a.id and o.is_current),
    (select count(*) from analytics_events ev where ev.app_id = a.id),
    (select max(ev.created_at) from analytics_events ev where ev.app_id = a.id),
    (select ev.environment from analytics_events ev where ev.app_id = a.id order by ev.created_at desc limit 1),
    (select count(*) from analytics_events ev where ev.app_id = a.id and ev.name = 'purchase_started'),
    (select count(*) from analytics_events ev where ev.app_id = a.id and ev.name = 'purchase_completed'),
    (select max(ev.created_at) from analytics_events ev where ev.app_id = a.id and ev.name = 'purchase_completed'),
    (select count(*) from analytics_subscriptions s where s.app_id = a.id),
    (select count(*) from analytics_subscriptions s where s.app_id = a.id and s.environment = 'release'),
    (select count(*) from analytics_notifications n where n.app_id = a.id and n.source = 'apple' and n.result not in ('rejected', 'error')),
    (select max(n.created_at) from analytics_notifications n where n.app_id = a.id and n.source = 'apple' and n.result not in ('rejected', 'error')),
    (select count(*) from analytics_notifications n where n.app_id = a.id and n.source = 'apple' and n.result in ('rejected', 'error') and n.created_at > now() - interval '24 hours'),
    (select count(*) from analytics_notifications n where n.app_id = a.id and n.source = 'play' and n.result not in ('rejected', 'error')),
    (select max(n.created_at) from analytics_notifications n where n.app_id = a.id and n.source = 'play' and n.result not in ('rejected', 'error')),
    (select count(*) from analytics_notifications n where n.app_id = a.id and n.source = 'play' and n.result in ('rejected', 'error') and n.created_at > now() - interval '24 hours')
  from analytics_apps a where a.id = p_app;
$$;
grant execute on function public.analytics_setup_status(uuid) to authenticated;
