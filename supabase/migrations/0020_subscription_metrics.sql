-- 0020: subscription and revenue metrics owners track: MRR over time with movement (new / churned), renewal cohorts,
-- revenue per payer by cohort (LTV curve), per-product performance (refund rate, trial conversion).
-- Subscription rows keep only the current state, so history is reconstructed from start and end dates (an estimate:
-- a plan change or a reactivation is seen as the subscription's latest state). Filters work as in 0019.
-- Touches analytics_* objects only.

-- A subscription's monthly value in USD.
create or replace function public.analytics_mrr_of(p_period text, p_amount numeric) returns numeric
language sql immutable as $$
  select case lower(coalesce(p_period, '')) when 'year' then p_amount / 12 when 'week' then p_amount * 4.345 when 'month' then p_amount else 0 end
$$;

drop function if exists public.analytics_subscriptions_summary(uuid, text);
drop function if exists public.analytics_subscriptions_list(uuid, text, text, integer);

create or replace function public.analytics_subscriptions_summary(p_app uuid, p_env text default 'release', p_filter jsonb default null)
returns table (active bigint, trial bigint, expired bigint, refunded bigint, will_cancel bigint,
               mrr_usd numeric, renewals_30d bigint, new_30d bigint, expired_30d bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  select
    count(*) filter (where status = 'active' and period <> 'lifetime'),
    count(*) filter (where status = 'trial'),
    count(*) filter (where status = 'expired'),
    count(*) filter (where status = 'refunded'),
    count(*) filter (where status = 'active' and period <> 'lifetime' and auto_renew = false),
    coalesce(sum(analytics_mrr_of(period, amount_usd)) filter (where status = 'active'), 0)::numeric,
    coalesce(sum(renewal_count) filter (where last_renewed_at >= now() - interval '30 days'), 0)::bigint,
    count(*) filter (where started_at >= now() - interval '30 days'),
    count(*) filter (where expired_at >= now() - interval '30 days' and status = 'expired')
  from analytics_subscriptions s where s.app_id = p_app and s.environment = p_env
    and (p_filter is null or s.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f));
end $$;

create or replace function public.analytics_subscriptions_list(
  p_app uuid, p_env text default 'release', p_status text default null, p_limit integer default 100, p_filter jsonb default null)
returns table (id bigint, user_id uuid, product_id text, period text, status text, auto_renew boolean,
               started_at timestamptz, expires_at timestamptz, last_renewed_at timestamptz, renewal_count integer,
               cancelled_at timestamptz, expired_at timestamptz, amount numeric, currency text, amount_usd numeric)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  select s.id, s.user_id, s.product_id, s.period, s.status, s.auto_renew, s.started_at, s.expires_at, s.last_renewed_at, s.renewal_count,
         s.cancelled_at, s.expired_at, s.amount, s.currency, s.amount_usd
  from analytics_subscriptions s
  where s.app_id = p_app and s.environment = p_env and (p_status is null or s.status = p_status)
    and (p_filter is null or s.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  order by s.updated_at desc limit least(greatest(p_limit, 1), 500);
end $$;

-- Per day: subscribers, MRR, and what moved it. A subscription is alive from the day it started until the day it ended
-- (expiry, refund) or, while still active, until now. Lifetime purchases are not subscriptions here.
create or replace function public.analytics_subscription_trend(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (day date, active_subs bigint, mrr_usd numeric, new_subs bigint, churned_subs bigint, new_mrr numeric, churned_mrr numeric)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with s as (
    select s.started_at::date as sd,
           case when s.status in ('active', 'trial') and (s.expires_at is null or s.expires_at > now()) then null
                else coalesce(s.expired_at, s.expires_at, s.updated_at)::date end as ed,
           analytics_mrr_of(s.period, s.amount_usd) as mrr
    from analytics_subscriptions s
    where s.app_id = p_app and s.environment = p_env and lower(coalesce(s.period, '')) <> 'lifetime'
      and (p_filter is null or s.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  ), days as (select g::date as day from generate_series(current_date - (greatest(p_days, 1) - 1), current_date, interval '1 day') g)
  select d.day,
         count(*) filter (where s.sd <= d.day and (s.ed is null or s.ed > d.day)),
         coalesce(sum(s.mrr) filter (where s.sd <= d.day and (s.ed is null or s.ed > d.day)), 0)::numeric,
         count(*) filter (where s.sd = d.day),
         count(*) filter (where s.ed = d.day),
         coalesce(sum(s.mrr) filter (where s.sd = d.day), 0)::numeric,
         coalesce(sum(s.mrr) filter (where s.ed = d.day), 0)::numeric
  from days d left join s on true group by d.day order by d.day;
end $$;

-- Renewal survival: of the subscriptions of one period length that started in each month, how many reached renewal k.
create or replace function public.analytics_renewal_cohorts(p_app uuid, p_period text default 'month', p_months integer default 6,
                                                            p_env text default 'release', p_filter jsonb default null)
returns table (cohort_month date, size bigint, r1 bigint, r2 bigint, r3 bigint, r4 bigint, r5 bigint, r6 bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  select date_trunc('month', s.started_at)::date, count(*),
         count(*) filter (where s.renewal_count >= 1), count(*) filter (where s.renewal_count >= 2), count(*) filter (where s.renewal_count >= 3),
         count(*) filter (where s.renewal_count >= 4), count(*) filter (where s.renewal_count >= 5), count(*) filter (where s.renewal_count >= 6)
  from analytics_subscriptions s
  where s.app_id = p_app and s.environment = p_env and lower(coalesce(s.period, '')) = lower(p_period)
    and s.started_at >= date_trunc('month', now()) - make_interval(months => greatest(p_months, 1) - 1)
    and (p_filter is null or s.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  group by 1 order by 1 desc;
end $$;

-- Revenue per payer by the month they first paid: the average cumulative revenue of a payer m months after their first
-- payment (net of refunds). Months not yet reached by a cohort still show what was earned so far.
create or replace function public.analytics_revenue_cohorts(p_app uuid, p_months integer default 6, p_env text default 'release', p_filter jsonb default null)
returns table (cohort_month date, payers bigint, m0 numeric, m1 numeric, m2 numeric, m3 numeric, m4 numeric, m5 numeric)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with pay as (
    select x.user_id, x.created_at,
           case when x.kind = 'refund' then -x.amount_usd else x.amount_usd end as amt
    from analytics_purchases x
    where x.app_id = p_app and x.environment = p_env and x.user_id is not null and x.kind in ('purchase', 'renewal', 'refund')
      and (p_filter is null or x.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  ), first as (
    select user_id, date_trunc('month', min(created_at) filter (where amt > 0)) as c from pay group by user_id having min(created_at) filter (where amt > 0) is not null
  ), j as (
    select f.c, f.user_id, p.amt,
           ((extract(year from date_trunc('month', p.created_at))::int * 12 + extract(month from date_trunc('month', p.created_at))::int)
            - (extract(year from f.c)::int * 12 + extract(month from f.c)::int)) as m
    from first f join pay p on p.user_id = f.user_id
    where f.c >= date_trunc('month', now()) - make_interval(months => greatest(p_months, 1) - 1)
  )
  select j.c::date, count(distinct j.user_id),
         round(coalesce(sum(j.amt) filter (where j.m <= 0), 0) / count(distinct j.user_id), 2),
         round(coalesce(sum(j.amt) filter (where j.m <= 1), 0) / count(distinct j.user_id), 2),
         round(coalesce(sum(j.amt) filter (where j.m <= 2), 0) / count(distinct j.user_id), 2),
         round(coalesce(sum(j.amt) filter (where j.m <= 3), 0) / count(distinct j.user_id), 2),
         round(coalesce(sum(j.amt) filter (where j.m <= 4), 0) / count(distinct j.user_id), 2),
         round(coalesce(sum(j.amt) filter (where j.m <= 5), 0) / count(distinct j.user_id), 2)
  from j group by j.c order by j.c desc;
end $$;

-- Per product: sales, refunds and how many trials turned into payments.
create or replace function public.analytics_product_performance(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (product_id text, purchases bigint, renewals bigint, refunds bigint, revenue_usd numeric, refund_rate_pct numeric,
               trials bigint, trials_converted bigint, trial_to_paid_pct numeric)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with ap as (
    select x.* from analytics_purchases x
    where x.app_id = p_app and x.environment = p_env
      and (p_filter is null or x.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  ), w as (select * from ap where created_at >= now() - make_interval(days => p_days)),
  agg as (
    select w.product_id,
           count(*) filter (where kind = 'purchase') as purchases, count(*) filter (where kind = 'renewal') as renewals,
           count(*) filter (where kind = 'refund') as refunds,
           coalesce(sum(amount_usd) filter (where kind in ('purchase', 'renewal')), 0) - coalesce(sum(amount_usd) filter (where kind = 'refund'), 0) as revenue,
           count(*) filter (where kind = 'trial_started') as trials,
           count(*) filter (where kind = 'trial_started' and exists (
             select 1 from ap b where b.user_id = w.user_id and b.product_id = w.product_id and b.kind in ('purchase', 'renewal') and b.amount_usd > 0 and b.created_at >= w.created_at)) as conv
    from w where w.product_id is not null group by w.product_id
  )
  select a.product_id, a.purchases, a.renewals, a.refunds, a.revenue,
         round(100.0 * a.refunds / nullif(a.purchases + a.renewals, 0), 1),
         a.trials, a.conv, round(100.0 * a.conv / nullif(a.trials, 0), 1)
  from agg a order by a.revenue desc;
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'analytics_subscriptions_summary(uuid, text, jsonb)', 'analytics_subscriptions_list(uuid, text, text, integer, jsonb)',
    'analytics_subscription_trend(uuid, integer, text, jsonb)', 'analytics_renewal_cohorts(uuid, text, integer, text, jsonb)',
    'analytics_revenue_cohorts(uuid, integer, text, jsonb)', 'analytics_product_performance(uuid, integer, text, jsonb)'
  ] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
