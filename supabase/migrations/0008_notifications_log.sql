-- 0008: log of App Store Server Notifications (what Apple sent and what we did with it).
create table public.analytics_notifications (
  id                      bigint generated always as identity primary key,
  app_id                  uuid not null references public.analytics_apps(id) on delete cascade,
  environment             text check (environment in ('debug','release')),   -- null when the payload could not be verified
  notification_uuid       text,
  notification_type       text,
  subtype                 text,
  product_id              text,
  original_transaction_id text,
  transaction_id          text,
  user_id                 uuid,
  result                  text not null,      -- recorded | duplicate | updated | no_change | ignored | rejected | error
  detail                  text,
  attempts                integer not null default 1,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now()
);
create unique index analytics_notifications_uuid_uq on public.analytics_notifications (app_id, notification_uuid) where notification_uuid is not null;
create index analytics_notifications_time_idx on public.analytics_notifications (app_id, created_at desc);
alter table public.analytics_notifications enable row level security;
create policy analytics_notifications_owner_read on public.analytics_notifications
  for select to authenticated
  using (public.analytics_is_admin() and exists (
    select 1 from public.analytics_apps a where a.id = analytics_notifications.app_id and a.owner_id = auth.uid()));

-- Written by the edge function only. Rejected requests are throttled (the app key is public, so anyone can post garbage).
create or replace function public.analytics_log_notification(
  p_app uuid, p_env text, p_uuid text, p_type text, p_subtype text, p_product text, p_original_txn text,
  p_txn text, p_user uuid, p_result text, p_detail text default null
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
                                       original_transaction_id, transaction_id, user_id, result, detail)
  values (p_app, case when p_env in ('debug','release') then p_env end, left(p_uuid, 64), left(p_type, 64), left(p_subtype, 64),
          left(p_product, 128), left(p_original_txn, 128), left(p_txn, 128), p_user, p_result, left(p_detail, 300))
  on conflict (app_id, notification_uuid) where notification_uuid is not null do update
    set attempts = analytics_notifications.attempts + 1, result = excluded.result, detail = excluded.detail, updated_at = now();
end $$;
revoke all on function public.analytics_log_notification(uuid, text, text, text, text, text, text, text, uuid, text, text) from public, anon, authenticated;
grant execute on function public.analytics_log_notification(uuid, text, text, text, text, text, text, text, uuid, text, text) to service_role;

create or replace function public.analytics_notifications_list(p_app uuid, p_env text default 'release', p_limit integer default 100)
returns table (id bigint, environment text, notification_type text, subtype text, product_id text, original_transaction_id text,
               user_id uuid, result text, detail text, attempts integer, created_at timestamptz)
language sql stable security invoker set search_path = public
as $$
  select id, environment, notification_type, subtype, product_id, original_transaction_id, user_id, result, detail, attempts, created_at
  from analytics_notifications
  where app_id = p_app and (environment = p_env or environment is null)
  order by created_at desc, id desc limit least(greatest(p_limit, 1), 500);
$$;

create or replace function public.analytics_notifications_summary(p_app uuid, p_env text default 'release')
returns table (total bigint, last_24h bigint, failed_24h bigint, last_received timestamptz)
language sql stable security invoker set search_path = public
as $$
  select count(*), count(*) filter (where created_at > now() - interval '24 hours'),
         count(*) filter (where created_at > now() - interval '24 hours' and result in ('rejected','error')),
         max(created_at)
  from analytics_notifications where app_id = p_app and (environment = p_env or environment is null);
$$;

-- Keep 90 days.
select cron.schedule('analytics-prune-notifications', '30 3 * * *',
  $cron$delete from public.analytics_notifications where created_at < now() - interval '90 days'$cron$);
