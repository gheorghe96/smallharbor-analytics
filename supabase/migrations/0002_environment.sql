-- Debug vs release data. Existing rows become 'release'.
alter table public.analytics_users  add column environment text not null default 'release' check (environment in ('debug','release'));
alter table public.analytics_events add column environment text not null default 'release' check (environment in ('debug','release'));

create index analytics_users_env_seen_idx  on public.analytics_users  (app_id, environment, last_seen desc);
create index analytics_events_env_time_idx on public.analytics_events (app_id, environment, created_at desc);

-- Replace ingest with an environment-aware version.
drop function public.analytics_ingest_batch(uuid, jsonb, jsonb, text);
create or replace function public.analytics_ingest_batch(
  p_app_id uuid, p_user jsonb, p_events jsonb, p_country text, p_environment text default 'release'
) returns integer
language plpgsql security definer set search_path = public
as $$
declare
  v_user uuid := (p_user->>'id')::uuid;
  v_env text := case when p_environment = 'debug' then 'debug' else 'release' end;
  v_count integer;
  v_sessions integer;
begin
  select count(*) into v_sessions
  from jsonb_array_elements(p_events) e where e->>'name' = 'session_start';

  insert into public.analytics_users as u (app_id, user_id, platform, os_version, app_version,
                                 device_model, locale, country, session_count, props, environment)
  values (p_app_id, v_user, p_user->>'platform', p_user->>'osVersion', p_user->>'appVersion',
          p_user->>'deviceModel', p_user->>'locale', p_country, v_sessions,
          coalesce(p_user->'props', '{}'::jsonb), v_env)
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
    props         = u.props || excluded.props;

  insert into public.analytics_events (app_id, user_id, name, screen, session_id, props, created_at, environment)
  select p_app_id, v_user,
         left(e->>'name', 64),
         left(e->>'screen', 128),
         left(e->>'sessionId', 64),
         case when jsonb_typeof(e->'props') = 'object' then e->'props' else '{}'::jsonb end,
         case when (e->>'ts')::timestamptz between now() - interval '7 days' and now() + interval '5 minutes'
              then (e->>'ts')::timestamptz else now() end,
         v_env
  from jsonb_array_elements(p_events) e
  where coalesce(e->>'name', '') <> '';

  get diagnostics v_count = row_count;
  return v_count;
end $$;
revoke all on function public.analytics_ingest_batch(uuid, jsonb, jsonb, text, text) from public, anon, authenticated;
grant execute on function public.analytics_ingest_batch(uuid, jsonb, jsonb, text, text) to service_role;

-- Dashboard queries: add p_env ('release' | 'debug').
drop function public.analytics_app_summary(uuid);
drop function public.analytics_daily_stats(uuid, integer);
drop function public.analytics_top_events(uuid, integer);
drop function public.analytics_funnel(uuid, text[], integer);
drop function public.analytics_top_screens(uuid, integer);

create or replace function public.analytics_app_summary(p_app uuid, p_env text default 'release')
returns table (total_users bigint, new_today bigint, dau bigint, wau bigint, mau bigint, events_today bigint)
language sql stable security invoker set search_path = public
as $$
  select
    (select count(*) from analytics_users where app_id = p_app and environment = p_env),
    (select count(*) from analytics_users where app_id = p_app and environment = p_env and first_seen >= date_trunc('day', now())),
    (select count(*) from analytics_users where app_id = p_app and environment = p_env and last_seen >= now() - interval '1 day'),
    (select count(*) from analytics_users where app_id = p_app and environment = p_env and last_seen >= now() - interval '7 days'),
    (select count(*) from analytics_users where app_id = p_app and environment = p_env and last_seen >= now() - interval '30 days'),
    (select count(*) from analytics_events where app_id = p_app and environment = p_env and created_at >= date_trunc('day', now()));
$$;

create or replace function public.analytics_daily_stats(p_app uuid, p_days integer default 30, p_env text default 'release')
returns table (day date, active_users bigint, new_users bigint, events bigint)
language sql stable security invoker set search_path = public
as $$
  with days as (
    select d::date as day from generate_series(
      (current_date - (p_days - 1)), current_date, interval '1 day') d
  ), act as (
    select created_at::date as day, count(distinct user_id) as au, count(*) as ev
    from analytics_events where app_id = p_app and environment = p_env and created_at >= current_date - (p_days - 1)
    group by 1
  ), nu as (
    select first_seen::date as day, count(*) as n
    from analytics_users where app_id = p_app and environment = p_env and first_seen >= current_date - (p_days - 1)
    group by 1
  )
  select days.day, coalesce(act.au, 0), coalesce(nu.n, 0), coalesce(act.ev, 0)
  from days left join act using (day) left join nu using (day)
  order by days.day;
$$;

create or replace function public.analytics_top_events(p_app uuid, p_days integer default 30, p_env text default 'release')
returns table (name text, total bigint, users bigint)
language sql stable security invoker set search_path = public
as $$
  select name, count(*), count(distinct user_id)
  from analytics_events
  where app_id = p_app and environment = p_env and created_at >= now() - make_interval(days => p_days)
  group by name order by 2 desc limit 100;
$$;

create or replace function public.analytics_funnel(p_app uuid, p_steps text[], p_days integer default 30, p_env text default 'release')
returns table (step integer, name text, users bigint)
language sql stable security invoker set search_path = public
as $$
  select s.ord::integer, s.n,
         (select count(distinct user_id) from analytics_events e
          where e.app_id = p_app and e.environment = p_env
            and (e.name = s.n or (e.name = 'screen_view' and e.screen = s.n))
            and e.created_at >= now() - make_interval(days => p_days))
  from unnest(p_steps) with ordinality as s(n, ord)
  order by s.ord;
$$;

create or replace function public.analytics_top_screens(p_app uuid, p_days integer default 30, p_env text default 'release')
returns table (screen text, views bigint, users bigint)
language sql stable security invoker set search_path = public
as $$
  select screen, count(*), count(distinct user_id)
  from analytics_events
  where app_id = p_app and environment = p_env and name = 'screen_view' and screen is not null
    and created_at >= now() - make_interval(days => p_days)
  group by screen order by 2 desc limit 100;
$$;
