-- Revenue, identify, retention, stickiness, event explorer, ordered funnels.

-- ---------------------------------------------------------------------------
-- Users: external id (your own account id, optional) + revenue aggregates
-- ---------------------------------------------------------------------------
alter table public.analytics_users
  add column external_id       text,
  add column revenue_usd       numeric(14,4) not null default 0,
  add column purchase_count    integer not null default 0,
  add column first_purchase_at timestamptz;
create index analytics_users_external_idx on public.analytics_users (app_id, external_id) where external_id is not null;
create index analytics_users_revenue_idx  on public.analytics_users (app_id, environment, revenue_usd desc);

-- ---------------------------------------------------------------------------
-- Purchases. kind: purchase (first/one-time), renewal, trial_started, refund, cancel.
-- Amounts are stored in the purchase currency and in approximate USD (analytics_fx).
-- ---------------------------------------------------------------------------
create table public.analytics_purchases (
  id             bigint generated always as identity primary key,
  app_id         uuid not null references public.analytics_apps(id) on delete cascade,
  user_id        uuid,
  environment    text not null default 'release' check (environment in ('debug','release')),
  kind           text not null check (kind in ('purchase','renewal','trial_started','refund','cancel')),
  product_id     text,
  amount         numeric(14,4) not null default 0,
  currency       text,
  amount_usd     numeric(14,4) not null default 0,
  period         text,                 -- week | month | year | lifetime | consumable | ...
  transaction_id text,
  source         text not null default 'sdk',   -- sdk | revenuecat
  created_at     timestamptz not null default now()
);
create unique index analytics_purchases_txn_uq on public.analytics_purchases (app_id, environment, kind, transaction_id)
  where transaction_id is not null;
create index analytics_purchases_app_time_idx on public.analytics_purchases (app_id, environment, created_at desc);
create index analytics_purchases_user_idx     on public.analytics_purchases (app_id, user_id, created_at desc);
alter table public.analytics_purchases enable row level security;
create policy analytics_purchases_owner_read on public.analytics_purchases
  for select to authenticated
  using (public.analytics_is_admin() and exists (
    select 1 from public.analytics_apps a where a.id = analytics_purchases.app_id and a.owner_id = auth.uid()));

-- Approximate USD per unit of currency. Edit freely (admin only, via SQL); used for the dashboard's USD totals.
create table public.analytics_fx (
  currency text primary key,
  usd_per_unit numeric(18,8) not null
);
alter table public.analytics_fx enable row level security;
create policy analytics_fx_read on public.analytics_fx for select to authenticated using (public.analytics_is_admin());
insert into public.analytics_fx (currency, usd_per_unit) values
  ('USD',1),('EUR',1.10),('GBP',1.30),('CAD',0.73),('AUD',0.65),('NZD',0.60),('JPY',0.0067),('CHF',1.12),
  ('SEK',0.095),('NOK',0.093),('DKK',0.147),('PLN',0.25),('CZK',0.044),('HUF',0.0027),('RON',0.22),('BGN',0.56),
  ('MDL',0.056),('UAH',0.024),('RUB',0.011),('TRY',0.027),('BRL',0.18),('MXN',0.05),('ARS',0.001),('CLP',0.001),
  ('COP',0.00024),('PEN',0.27),('INR',0.012),('CNY',0.14),('KRW',0.00073),('SGD',0.75),('HKD',0.128),
  ('TWD',0.031),('THB',0.029),('IDR',0.000061),('MYR',0.22),('PHP',0.017),('VND',0.00004),('ZAR',0.055),
  ('ILS',0.27),('AED',0.272),('SAR',0.267),('EGP',0.02),('NGN',0.0006),('KZT',0.002);

-- ---------------------------------------------------------------------------
-- Record one purchase event. Returns true if it was new (false = duplicate transaction).
-- Used by the ingest function and the RevenueCat webhook (service role only).
-- ---------------------------------------------------------------------------
create or replace function public.analytics_record_purchase(
  p_app uuid, p_user uuid, p_env text, p_kind text, p_product text, p_amount numeric,
  p_currency text, p_period text, p_txn text, p_source text, p_ts timestamptz default now()
) returns boolean
language plpgsql security definer set search_path = public
as $$
declare
  v_cur text := upper(nullif(left(p_currency, 3), ''));
  v_rate numeric;
  v_usd numeric;
  v_amt numeric := greatest(coalesce(p_amount, 0), 0);
  v_id bigint;
begin
  if p_kind not in ('purchase','renewal','trial_started','refund','cancel') then return false; end if;
  select usd_per_unit into v_rate from analytics_fx where currency = coalesce(v_cur, 'USD');
  v_usd := round(v_amt * coalesce(v_rate, case when v_cur is null then 1 else 0 end), 4);
  if p_kind in ('trial_started','cancel') then v_amt := 0; v_usd := 0; end if;

  insert into analytics_purchases (app_id, user_id, environment, kind, product_id, amount, currency, amount_usd,
                                   period, transaction_id, source, created_at)
  values (p_app, p_user, p_env, p_kind, left(p_product, 128), v_amt, v_cur, v_usd, left(p_period, 32),
          left(p_txn, 128), p_source,
          case when p_ts between now() - interval '30 days' and now() + interval '5 minutes' then p_ts else now() end)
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
  return true;
end $$;
revoke all on function public.analytics_record_purchase(uuid, uuid, text, text, text, numeric, text, text, text, text, timestamptz) from public, anon, authenticated;
grant execute on function public.analytics_record_purchase(uuid, uuid, text, text, text, numeric, text, text, text, text, timestamptz) to service_role;

-- ---------------------------------------------------------------------------
-- Ingest: + externalId, + purchase events (purchase / renewal / trial_started / refund / cancel).
-- A purchase event with a transactionId that was already recorded is dropped entirely.
-- ---------------------------------------------------------------------------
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
           v_props->>'currency', v_props->>'period', v_props->>'transactionId', 'sdk', v_ts) then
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
-- Dashboard queries (security invoker: RLS applies). p_env = 'release' | 'debug'.
-- ---------------------------------------------------------------------------
create or replace function public.analytics_revenue_summary(p_app uuid, p_days integer default 30, p_env text default 'release')
returns table (revenue_usd numeric, refunds_usd numeric, purchases bigint, renewals bigint, trials bigint,
               paying_users bigint, total_users bigint, arpu numeric, arppu numeric, trial_to_paid_pct numeric,
               all_time_revenue_usd numeric)
language sql stable security invoker set search_path = public
as $$
  with p as (
    select * from analytics_purchases
    where app_id = p_app and environment = p_env and created_at >= now() - make_interval(days => p_days)
  ), t as (
    select count(*) as users from analytics_users where app_id = p_app and environment = p_env
  ), trial_users as (
    select distinct user_id from p where kind = 'trial_started' and user_id is not null
  ), converted as (
    select distinct tu.user_id from trial_users tu
    join analytics_purchases x on x.app_id = p_app and x.environment = p_env and x.user_id = tu.user_id
      and x.kind in ('purchase','renewal') and x.amount_usd > 0
  )
  select
    coalesce(sum(p.amount_usd) filter (where p.kind in ('purchase','renewal')), 0),
    coalesce(sum(p.amount_usd) filter (where p.kind = 'refund'), 0),
    count(*) filter (where p.kind = 'purchase'),
    count(*) filter (where p.kind = 'renewal'),
    count(*) filter (where p.kind = 'trial_started'),
    count(distinct p.user_id) filter (where p.kind in ('purchase','renewal') and p.amount_usd > 0),
    (select users from t),
    round(coalesce(sum(p.amount_usd) filter (where p.kind in ('purchase','renewal')), 0)::numeric / nullif((select users from t), 0), 4),
    round(coalesce(sum(p.amount_usd) filter (where p.kind in ('purchase','renewal')), 0)::numeric
          / nullif(count(distinct p.user_id) filter (where p.kind in ('purchase','renewal') and p.amount_usd > 0), 0), 4),
    round(100.0 * (select count(*) from converted) / nullif((select count(*) from trial_users), 0), 1),
    (select coalesce(sum(amount_usd) filter (where kind in ('purchase','renewal')), 0)
       - coalesce(sum(amount_usd) filter (where kind = 'refund'), 0)
     from analytics_purchases where app_id = p_app and environment = p_env)
  from p;
$$;

create or replace function public.analytics_revenue_daily(p_app uuid, p_days integer default 30, p_env text default 'release')
returns table (day date, revenue_usd numeric, purchases bigint, new_payers bigint, trials bigint)
language sql stable security invoker set search_path = public
as $$
  with days as (
    select d::date as day from generate_series(current_date - (p_days - 1), current_date, interval '1 day') d
  ), r as (
    select created_at::date as day,
           sum(amount_usd) filter (where kind in ('purchase','renewal')) - coalesce(sum(amount_usd) filter (where kind = 'refund'), 0) as rev,
           count(*) filter (where kind in ('purchase','renewal')) as n,
           count(*) filter (where kind = 'trial_started') as tr
    from analytics_purchases
    where app_id = p_app and environment = p_env and created_at >= current_date - (p_days - 1)
    group by 1
  ), np as (
    select first_purchase_at::date as day, count(*) as n from analytics_users
    where app_id = p_app and environment = p_env and first_purchase_at >= current_date - (p_days - 1) group by 1
  )
  select days.day, coalesce(r.rev, 0), coalesce(r.n, 0), coalesce(np.n, 0), coalesce(r.tr, 0)
  from days left join r using (day) left join np using (day) order by days.day;
$$;

create or replace function public.analytics_revenue_by(p_app uuid, p_dim text, p_days integer default 30, p_env text default 'release')
returns table (label text, revenue_usd numeric, purchases bigint, users bigint)
language sql stable security invoker set search_path = public
as $$
  select coalesce(case p_dim
           when 'product'  then p.product_id
           when 'country'  then u.country
           when 'platform' then u.platform
           when 'period'   then p.period
           when 'currency' then p.currency
           when 'version'  then u.app_version end, 'unknown'),
         sum(p.amount_usd) filter (where p.kind in ('purchase','renewal'))
           - coalesce(sum(p.amount_usd) filter (where p.kind = 'refund'), 0),
         count(*) filter (where p.kind in ('purchase','renewal')),
         count(distinct p.user_id) filter (where p.kind in ('purchase','renewal'))
  from analytics_purchases p
  left join analytics_users u on u.app_id = p.app_id and u.user_id = p.user_id
  where p.app_id = p_app and p.environment = p_env and p.created_at >= now() - make_interval(days => p_days)
    and p.kind in ('purchase','renewal','refund')
  group by 1 order by 2 desc nulls last limit 50;
$$;

create or replace function public.analytics_retention(p_app uuid, p_days integer default 30, p_env text default 'release')
returns table (cohort_day date, size bigint, d1 bigint, d3 bigint, d7 bigint, d14 bigint, d30 bigint)
language sql stable security invoker set search_path = public
as $$
  with cohort as (
    select user_id, first_seen::date as d0 from analytics_users
    where app_id = p_app and environment = p_env and first_seen >= current_date - (p_days - 1)
  ), act as (
    select distinct user_id, created_at::date as d from analytics_events
    where app_id = p_app and environment = p_env and created_at >= current_date - (p_days - 1)
  )
  select c.d0, count(distinct c.user_id),
         count(distinct c.user_id) filter (where a.d = c.d0 + 1),
         count(distinct c.user_id) filter (where a.d = c.d0 + 3),
         count(distinct c.user_id) filter (where a.d = c.d0 + 7),
         count(distinct c.user_id) filter (where a.d = c.d0 + 14),
         count(distinct c.user_id) filter (where a.d = c.d0 + 30)
  from cohort c left join act a on a.user_id = c.user_id
  group by c.d0 order by c.d0 desc;
$$;

create or replace function public.analytics_stickiness(p_app uuid, p_days integer default 30, p_env text default 'release')
returns table (day date, dau bigint, wau bigint, mau bigint)
language sql stable security invoker set search_path = public
as $$
  with ev as (
    select distinct user_id, created_at::date as d from analytics_events
    where app_id = p_app and environment = p_env and created_at >= current_date - (p_days - 1) - 29
  )
  select g.day,
         (select count(distinct user_id) from ev where d = g.day),
         (select count(distinct user_id) from ev where d between g.day - 6 and g.day),
         (select count(distinct user_id) from ev where d between g.day - 29 and g.day)
  from (select d::date as day from generate_series(current_date - (p_days - 1), current_date, interval '1 day') d) g
  order by g.day;
$$;

create or replace function public.analytics_event_trend(p_app uuid, p_name text, p_days integer default 30, p_env text default 'release')
returns table (day date, total bigint, users bigint)
language sql stable security invoker set search_path = public
as $$
  with days as (select d::date as day from generate_series(current_date - (p_days - 1), current_date, interval '1 day') d),
  x as (
    select created_at::date as day, count(*) as n, count(distinct user_id) as u from analytics_events
    where app_id = p_app and environment = p_env and created_at >= current_date - (p_days - 1)
      and (name = p_name or (name = 'screen_view' and screen = p_name))
    group by 1
  )
  select days.day, coalesce(x.n, 0), coalesce(x.u, 0) from days left join x using (day) order by days.day;
$$;

create or replace function public.analytics_event_props(p_app uuid, p_name text, p_days integer default 30, p_env text default 'release')
returns table (key text, events bigint)
language sql stable security invoker set search_path = public
as $$
  select k.key, count(*) from analytics_events e, jsonb_object_keys(e.props) as k(key)
  where e.app_id = p_app and e.environment = p_env and e.name = p_name
    and e.created_at >= now() - make_interval(days => p_days)
  group by k.key order by 2 desc limit 30;
$$;

create or replace function public.analytics_event_breakdown(p_app uuid, p_name text, p_key text, p_days integer default 30, p_env text default 'release')
returns table (value text, total bigint, users bigint)
language sql stable security invoker set search_path = public
as $$
  select coalesce(e.props->>p_key, '(not set)'), count(*), count(distinct e.user_id)
  from analytics_events e
  where e.app_id = p_app and e.environment = p_env and e.name = p_name
    and e.created_at >= now() - make_interval(days => p_days)
  group by 1 order by 2 desc limit 50;
$$;

create or replace function public.analytics_user_breakdown(p_app uuid, p_dim text, p_days integer default 30, p_env text default 'release')
returns table (label text, users bigint)
language sql stable security invoker set search_path = public
as $$
  select coalesce(case p_dim
           when 'platform' then platform when 'app_version' then app_version when 'os_version' then os_version
           when 'country' then country when 'locale' then locale when 'device_model' then device_model end, 'unknown'),
         count(*)
  from analytics_users
  where app_id = p_app and environment = p_env and last_seen >= now() - make_interval(days => p_days)
  group by 1 order by 2 desc limit 30;
$$;

-- Ordered funnel: a user counts at step N only if they did steps 1..N in order, each within
-- p_window_hours of step 1. A step matches an event name or a screen name (via screen_view).
create or replace function public.analytics_funnel_ordered(p_app uuid, p_steps text[], p_days integer default 30,
                                                           p_env text default 'release', p_window_hours integer default 168)
returns table (step integer, name text, users bigint)
language sql stable security invoker set search_path = public
as $$
  with recursive ev as (
    select id, user_id, created_at, name, screen from analytics_events
    where app_id = p_app and environment = p_env and created_at >= now() - make_interval(days => p_days)
  ), walk(step, user_id, t0, t, tid) as (
    (select distinct on (e.user_id) 1, e.user_id, e.created_at, e.created_at, e.id
     from ev e where e.name = p_steps[1] or (e.name = 'screen_view' and e.screen = p_steps[1])
     order by e.user_id, e.created_at, e.id)
    union all
    select w.step + 1, w.user_id, w.t0, nx.t, nx.tid
    from walk w
    cross join lateral (
      select e.created_at as t, e.id as tid from ev e
      where e.user_id = w.user_id and (e.created_at, e.id) > (w.t, w.tid)
        and e.created_at <= w.t0 + make_interval(hours => p_window_hours)
        and (e.name = p_steps[w.step + 1] or (e.name = 'screen_view' and e.screen = p_steps[w.step + 1]))
      order by e.created_at, e.id limit 1
    ) nx
    where w.step < coalesce(array_length(p_steps, 1), 0)
  )
  select s.ord::integer, s.n, count(w.user_id)
  from unnest(p_steps) with ordinality as s(n, ord)
  left join walk w on w.step = s.ord
  group by s.ord, s.n order by s.ord;
$$;
