-- 0004: subscription lifecycle. One row per subscription (original transaction), kept current by
-- purchase events from the SDK (and later by Apple server notifications), expired by a daily job.
-- Touches analytics_* objects only.

create table public.analytics_subscriptions (
  id                      bigint generated always as identity primary key,
  app_id                  uuid not null references public.analytics_apps(id) on delete cascade,
  environment             text not null default 'release' check (environment in ('debug','release')),
  original_transaction_id text not null,
  user_id                 uuid,
  product_id              text,
  period                  text,                  -- week | month | year | lifetime
  status                  text not null check (status in ('trial','active','expired','refunded')),
  auto_renew              boolean,               -- null = unknown
  started_at              timestamptz not null default now(),
  expires_at              timestamptz,           -- null for lifetime
  last_renewed_at         timestamptz,
  renewal_count           integer not null default 0,
  cancelled_at            timestamptz,           -- auto-renew switched off (still active until expires_at)
  expired_at              timestamptz,
  amount                  numeric(14,4) not null default 0,
  currency                text,
  amount_usd              numeric(14,4) not null default 0,   -- latest charge
  source                  text not null default 'sdk',        -- sdk | apple
  updated_at              timestamptz not null default now(),
  unique (app_id, environment, original_transaction_id)
);
create index analytics_subs_status_idx on public.analytics_subscriptions (app_id, environment, status, expires_at);
create index analytics_subs_user_idx   on public.analytics_subscriptions (app_id, user_id);
alter table public.analytics_subscriptions enable row level security;
create policy analytics_subs_owner_read on public.analytics_subscriptions
  for select to authenticated
  using (public.analytics_is_admin() and exists (
    select 1 from public.analytics_apps a where a.id = analytics_subscriptions.app_id and a.owner_id = auth.uid()));

-- Apply one purchase-type event to the subscription row. Out-of-order safe: expires_at only moves forward.
create or replace function public.analytics_apply_subscription(
  p_app uuid, p_user uuid, p_env text, p_kind text, p_product text, p_period text,
  p_original_txn text, p_expires timestamptz, p_auto_renew boolean,
  p_amount numeric, p_currency text, p_amount_usd numeric, p_source text, p_ts timestamptz
) returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_lifetime boolean := lower(coalesce(p_period, '')) in ('lifetime', 'forever');
  v_status text;
begin
  if p_original_txn is null or p_kind not in ('purchase','renewal','trial_started','refund','cancel') then return; end if;
  -- consumables are not subscriptions
  if lower(coalesce(p_period, '')) = 'consumable' then return; end if;

  v_status := case p_kind when 'trial_started' then 'trial' when 'refund' then 'refunded' else 'active' end;

  insert into analytics_subscriptions as s (app_id, environment, original_transaction_id, user_id, product_id, period, status,
      auto_renew, started_at, expires_at, last_renewed_at, renewal_count, cancelled_at, expired_at,
      amount, currency, amount_usd, source, updated_at)
  values (p_app, p_env, p_original_txn, p_user, left(p_product, 128), left(p_period, 32), v_status,
      case when p_kind = 'cancel' then false else coalesce(p_auto_renew, case when v_lifetime then false end) end,
      p_ts, case when v_lifetime then null else p_expires end,
      case when p_kind = 'renewal' then p_ts end, case when p_kind = 'renewal' then 1 else 0 end,
      case when p_kind = 'cancel' then p_ts end, case when p_kind = 'refund' then p_ts end,
      case when p_kind in ('purchase','renewal') then p_amount else 0 end, upper(left(p_currency, 3)),
      case when p_kind in ('purchase','renewal') then p_amount_usd else 0 end, p_source, now())
  on conflict (app_id, environment, original_transaction_id) do update set
    user_id         = coalesce(s.user_id, excluded.user_id),
    product_id      = coalesce(excluded.product_id, s.product_id),
    period          = coalesce(excluded.period, s.period),
    status          = case
                        when p_kind = 'refund' then 'refunded'
                        when s.status = 'refunded' then 'refunded'
                        when p_kind = 'trial_started' and s.status in ('active') then s.status
                        when p_kind = 'cancel' then s.status
                        when p_kind in ('purchase','renewal') then 'active'
                        else excluded.status end,
    auto_renew      = case when p_kind = 'cancel' then false
                           when p_kind in ('purchase','renewal') and p_auto_renew is not null then p_auto_renew
                           else coalesce(s.auto_renew, excluded.auto_renew) end,
    -- an expired subscription that renews (e.g. SDK resync) comes back; cancel stays cancelled until next renewal
    expires_at      = case when v_lifetime then null else greatest(s.expires_at, excluded.expires_at) end,
    last_renewed_at = case when p_kind = 'renewal' then greatest(s.last_renewed_at, p_ts) else s.last_renewed_at end,
    renewal_count   = s.renewal_count + case when p_kind = 'renewal' then 1 else 0 end,
    cancelled_at    = case when p_kind = 'cancel' then p_ts
                           when p_kind in ('purchase','renewal') and coalesce(p_auto_renew, true) then null
                           else s.cancelled_at end,
    expired_at      = case when p_kind = 'refund' then p_ts
                           when p_kind in ('purchase','renewal') then null
                           else s.expired_at end,
    amount          = case when p_kind in ('purchase','renewal') then excluded.amount else s.amount end,
    currency        = coalesce(excluded.currency, s.currency),
    amount_usd      = case when p_kind in ('purchase','renewal') then excluded.amount_usd else s.amount_usd end,
    updated_at      = now();
end $$;
revoke all on function public.analytics_apply_subscription(uuid, uuid, text, text, text, text, text, timestamptz, boolean, numeric, text, numeric, text, timestamptz) from public, anon, authenticated;
grant execute on function public.analytics_apply_subscription(uuid, uuid, text, text, text, text, text, timestamptz, boolean, numeric, text, numeric, text, timestamptz) to service_role;

-- Daily job: a subscription whose end date is more than the grace period in the past is expired.
-- The grace covers renewals that happened while the app was closed (the SDK only learns on next launch).
create or replace function public.analytics_expire_subscriptions(p_grace interval default interval '3 days')
returns integer
language plpgsql security definer set search_path = public
as $$
declare v_n integer;
begin
  update analytics_subscriptions
     set status = 'expired', expired_at = now(), updated_at = now()
   where status in ('active', 'trial') and expires_at is not null and expires_at < now() - p_grace;
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function public.analytics_expire_subscriptions(interval) from public, anon, authenticated;
grant execute on function public.analytics_expire_subscriptions(interval) to service_role;

-- record_purchase: + original transaction, expiry and auto-renew; feeds the subscription table.
drop function public.analytics_record_purchase(uuid, uuid, text, text, text, numeric, text, text, text, text, timestamptz);
create or replace function public.analytics_record_purchase(
  p_app uuid, p_user uuid, p_env text, p_kind text, p_product text, p_amount numeric,
  p_currency text, p_period text, p_txn text, p_source text, p_ts timestamptz default now(),
  p_original_txn text default null, p_expires timestamptz default null, p_auto_renew boolean default null
) returns boolean
language plpgsql security definer set search_path = public
as $$
declare
  v_cur text := upper(nullif(left(p_currency, 3), ''));
  v_rate numeric;
  v_usd numeric;
  v_amt numeric := greatest(coalesce(p_amount, 0), 0);
  v_id bigint;
  v_at timestamptz := case when p_ts between now() - interval '30 days' and now() + interval '5 minutes' then p_ts else now() end;
begin
  if p_kind not in ('purchase','renewal','trial_started','refund','cancel') then return false; end if;
  select usd_per_unit into v_rate from analytics_fx where currency = coalesce(v_cur, 'USD');
  v_usd := round(v_amt * coalesce(v_rate, case when v_cur is null then 1 else 0 end), 4);
  if p_kind in ('trial_started','cancel') then v_amt := 0; v_usd := 0; end if;

  insert into analytics_purchases (app_id, user_id, environment, kind, product_id, amount, currency, amount_usd,
                                   period, transaction_id, source, created_at)
  values (p_app, p_user, p_env, p_kind, left(p_product, 128), v_amt, v_cur, v_usd, left(p_period, 32),
          left(p_txn, 128), p_source, v_at)
  on conflict (app_id, environment, kind, transaction_id) where transaction_id is not null do nothing
  returning id into v_id;
  if v_id is null then return false; end if;

  if p_user is not null then
    if p_kind in ('purchase','renewal') then
      update analytics_users set revenue_usd = revenue_usd + v_usd, purchase_count = purchase_count + 1,
             first_purchase_at = coalesce(first_purchase_at, now())
       where app_id = p_app and user_id = p_user;
    elsif p_kind = 'refund' then
      update analytics_users set revenue_usd = greatest(revenue_usd - v_usd, 0)
       where app_id = p_app and user_id = p_user;
    end if;
  end if;

  perform analytics_apply_subscription(p_app, p_user, p_env, p_kind, p_product, p_period,
            coalesce(p_original_txn, p_txn), p_expires, p_auto_renew, v_amt, v_cur, v_usd, p_source, v_at);
  return true;
end $$;
revoke all on function public.analytics_record_purchase(uuid, uuid, text, text, text, numeric, text, text, text, text, timestamptz, text, timestamptz, boolean) from public, anon, authenticated;
grant execute on function public.analytics_record_purchase(uuid, uuid, text, text, text, numeric, text, text, text, text, timestamptz, text, timestamptz, boolean) to service_role;

-- Ingest: pass originalTransactionId / expiresAt / autoRenew through.
create or replace function public.analytics_ingest_batch(
  p_app_id uuid, p_user jsonb, p_events jsonb, p_country text, p_environment text default 'release'
) returns integer
language plpgsql security definer set search_path = public
as $$
declare
  v_user uuid := (p_user->>'id')::uuid;
  v_env text := case when p_environment = 'debug' then 'debug' else 'release' end;
  v_count integer := 0;
  v_sessions integer;
  e jsonb;
  v_ts timestamptz;
  v_props jsonb;
  v_name text;
begin
  select count(*) into v_sessions
  from jsonb_array_elements(p_events) x where x->>'name' = 'session_start';

  insert into public.analytics_users as u (app_id, user_id, platform, os_version, app_version,
                                 device_model, locale, country, session_count, props, environment, external_id)
  values (p_app_id, v_user, p_user->>'platform', p_user->>'osVersion', p_user->>'appVersion',
          p_user->>'deviceModel', p_user->>'locale', p_country, v_sessions,
          coalesce(p_user->'props', '{}'::jsonb), v_env, left(nullif(p_user->>'externalId', ''), 128))
  on conflict (app_id, user_id) do update set
    last_seen     = now(),
    environment   = excluded.environment,
    platform      = coalesce(excluded.platform, u.platform),
    os_version    = coalesce(excluded.os_version, u.os_version),
    app_version   = coalesce(excluded.app_version, u.app_version),
    device_model  = coalesce(excluded.device_model, u.device_model),
    locale        = coalesce(excluded.locale, u.locale),
    country       = coalesce(excluded.country, u.country),
    session_count = u.session_count + v_sessions,
    props         = u.props || excluded.props,
    external_id   = coalesce(excluded.external_id, u.external_id);

  for e in select * from jsonb_array_elements(p_events) loop
    v_name := left(e->>'name', 64);
    continue when coalesce(v_name, '') = '';
    v_props := case when jsonb_typeof(e->'props') = 'object' then e->'props' else '{}'::jsonb end;
    v_ts := case when (e->>'ts')::timestamptz between now() - interval '7 days' and now() + interval '5 minutes'
                 then (e->>'ts')::timestamptz else now() end;

    if v_name in ('purchase','renewal','trial_started','refund','cancel') then
      if not analytics_record_purchase(
           p_app_id, v_user, v_env, v_name,
           v_props->>'productId',
           case when (v_props->>'amount') ~ '^[0-9]+(\.[0-9]+)?$' then (v_props->>'amount')::numeric else 0 end,
           v_props->>'currency', v_props->>'period', v_props->>'transactionId', 'sdk', v_ts,
           left(nullif(v_props->>'originalTransactionId', ''), 128),
           case when (v_props->>'expiresAt') ~ '^\d{4}-\d{2}-\d{2}' then (v_props->>'expiresAt')::timestamptz end,
           case when v_props->>'autoRenew' in ('true','false') then (v_props->>'autoRenew')::boolean end) then
        continue; -- duplicate transaction: skip the event too
      end if;
    end if;

    insert into public.analytics_events (app_id, user_id, name, screen, session_id, props, created_at, environment)
    values (p_app_id, v_user, v_name, left(e->>'screen', 128), left(e->>'sessionId', 64), v_props, v_ts, v_env);
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- ---------------------------------------------------------------------------
-- Dashboard queries (security invoker). p_env = 'release' | 'debug'.
-- ---------------------------------------------------------------------------
create or replace function public.analytics_subscriptions_summary(p_app uuid, p_env text default 'release')
returns table (active bigint, trial bigint, expired bigint, refunded bigint, will_cancel bigint,
               mrr_usd numeric, renewals_30d bigint, new_30d bigint, expired_30d bigint)
language sql stable security invoker set search_path = public
as $$
  select
    count(*) filter (where status = 'active' and period <> 'lifetime'),
    count(*) filter (where status = 'trial'),
    count(*) filter (where status = 'expired'),
    count(*) filter (where status = 'refunded'),
    count(*) filter (where status = 'active' and period <> 'lifetime' and auto_renew = false),
    coalesce(sum(case lower(period) when 'year' then amount_usd / 12 when 'week' then amount_usd * 4.345
                     when 'month' then amount_usd else 0 end) filter (where status = 'active'), 0)::numeric,
    coalesce(sum(renewal_count) filter (where last_renewed_at >= now() - interval '30 days'), 0)::bigint,
    count(*) filter (where started_at >= now() - interval '30 days'),
    count(*) filter (where expired_at >= now() - interval '30 days' and status = 'expired')
  from analytics_subscriptions where app_id = p_app and environment = p_env;
$$;

create or replace function public.analytics_subscriptions_list(
  p_app uuid, p_env text default 'release', p_status text default null, p_limit integer default 100)
returns table (id bigint, user_id uuid, product_id text, period text, status text, auto_renew boolean,
               started_at timestamptz, expires_at timestamptz, last_renewed_at timestamptz, renewal_count integer,
               cancelled_at timestamptz, expired_at timestamptz, amount numeric, currency text, amount_usd numeric)
language sql stable security invoker set search_path = public
as $$
  select id, user_id, product_id, period, status, auto_renew, started_at, expires_at, last_renewed_at, renewal_count,
         cancelled_at, expired_at, amount, currency, amount_usd
  from analytics_subscriptions
  where app_id = p_app and environment = p_env and (p_status is null or status = p_status)
  order by updated_at desc limit least(greatest(p_limit, 1), 500);
$$;

create or replace function public.analytics_purchases_list(p_app uuid, p_env text default 'release', p_limit integer default 100)
returns table (id bigint, user_id uuid, kind text, product_id text, amount numeric, currency text,
               amount_usd numeric, period text, transaction_id text, source text, created_at timestamptz)
language sql stable security invoker set search_path = public
as $$
  select id, user_id, kind, product_id, amount, currency, amount_usd, period, transaction_id, source, created_at
  from analytics_purchases where app_id = p_app and environment = p_env
  order by created_at desc, id desc limit least(greatest(p_limit, 1), 500);
$$;

-- Daily expiry at 03:15 UTC.
create extension if not exists pg_cron;
select cron.schedule('analytics-expire-subscriptions', '15 3 * * *', $cron$select public.analytics_expire_subscriptions()$cron$);
