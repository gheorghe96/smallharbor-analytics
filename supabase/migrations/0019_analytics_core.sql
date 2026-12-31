-- 0019: analytics core upgrade.
--   * per-app time zone (days are bucketed in the app's zone, not UTC)
--   * filters: one jsonb filter understood by every report; saved segments
--   * rollups so the overview does not scan every event (daily totals + one row per user per active day)
--   * retention on a chosen event / "on or after" / weekly, funnel breakdown, conversion timing, paywall exits,
--     paths, frequency, version releases
--   * annotations and event definitions
-- Touches analytics_* objects only. Reports are security invoker: row level security still applies.
--
-- Filter shape (all keys optional, arrays match any value):
--   {"platform":["ios"],"country":["US"],"app_version":["1.2.0"],"os_version":[],"locale":[],"paying":true,
--    "has_account":true,"new_days":30,"props":{"plan":"pro"}}

-- ---------------------------------------------------------------------------------------------------------------
-- time zone
alter table public.analytics_apps add column if not exists timezone text not null default 'UTC';

create or replace function public.analytics_check_timezone() returns trigger
language plpgsql as $$
begin
  if not exists (select 1 from pg_timezone_names where name = new.timezone) then
    raise exception 'unknown time zone %', new.timezone using errcode = '22023';
  end if;
  return new;
end $$;
drop trigger if exists analytics_apps_check_tz on public.analytics_apps;
create trigger analytics_apps_check_tz before insert or update of timezone on public.analytics_apps
  for each row execute function public.analytics_check_timezone();

-- Makes ::date, current_date and date_trunc follow the app's zone for the rest of this transaction.
create or replace function public.analytics_use_tz(p_app uuid) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  perform set_config('timezone', coalesce((select timezone from analytics_apps where id = p_app), 'UTC'), true);
end $$;
revoke all on function public.analytics_use_tz(uuid) from public, anon;
grant execute on function public.analytics_use_tz(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------------------------------------------
-- filters
create or replace function public.analytics_filtered_users(p_app uuid, p_env text, p_filter jsonb)
returns table (user_id uuid)
language sql stable security invoker set search_path = public
as $$
  select u.user_id from analytics_users u
  where u.app_id = p_app and u.environment = p_env
    and (jsonb_typeof(p_filter->'platform') is distinct from 'array' or jsonb_array_length(p_filter->'platform') = 0
         or u.platform in (select jsonb_array_elements_text(p_filter->'platform')))
    and (jsonb_typeof(p_filter->'country') is distinct from 'array' or jsonb_array_length(p_filter->'country') = 0
         or u.country in (select jsonb_array_elements_text(p_filter->'country')))
    and (jsonb_typeof(p_filter->'app_version') is distinct from 'array' or jsonb_array_length(p_filter->'app_version') = 0
         or u.app_version in (select jsonb_array_elements_text(p_filter->'app_version')))
    and (jsonb_typeof(p_filter->'os_version') is distinct from 'array' or jsonb_array_length(p_filter->'os_version') = 0
         or u.os_version in (select jsonb_array_elements_text(p_filter->'os_version')))
    and (jsonb_typeof(p_filter->'locale') is distinct from 'array' or jsonb_array_length(p_filter->'locale') = 0
         or u.locale in (select jsonb_array_elements_text(p_filter->'locale')))
    and (jsonb_typeof(p_filter->'paying') is distinct from 'boolean' or ((coalesce(u.revenue_usd, 0) > 0) = (p_filter->>'paying')::boolean))
    and (jsonb_typeof(p_filter->'has_account') is distinct from 'boolean' or ((u.external_id is not null) = (p_filter->>'has_account')::boolean))
    and (jsonb_typeof(p_filter->'new_days') is distinct from 'number' or u.first_seen >= now() - make_interval(days => (p_filter->>'new_days')::int))
    and (jsonb_typeof(p_filter->'props') is distinct from 'object' or u.props @> (p_filter->'props'));
$$;
revoke all on function public.analytics_filtered_users(uuid, text, jsonb) from public, anon;
grant execute on function public.analytics_filtered_users(uuid, text, jsonb) to authenticated;

-- What the filter bar can offer: the values that exist.
create or replace function public.analytics_filter_options(p_app uuid, p_env text default 'release')
returns jsonb
language sql stable security invoker set search_path = public
as $$
  select jsonb_build_object(
    'platform',    coalesce((select jsonb_agg(v order by n desc) from (select platform v, count(*) n from analytics_users where app_id = p_app and environment = p_env and platform is not null group by 1 order by 2 desc limit 20) x), '[]'),
    'country',     coalesce((select jsonb_agg(v order by n desc) from (select country v, count(*) n from analytics_users where app_id = p_app and environment = p_env and country is not null group by 1 order by 2 desc limit 40) x), '[]'),
    'app_version', coalesce((select jsonb_agg(v order by n desc) from (select app_version v, count(*) n from analytics_users where app_id = p_app and environment = p_env and app_version is not null group by 1 order by 2 desc limit 30) x), '[]'),
    'os_version',  coalesce((select jsonb_agg(v order by n desc) from (select os_version v, count(*) n from analytics_users where app_id = p_app and environment = p_env and os_version is not null group by 1 order by 2 desc limit 30) x), '[]'),
    'locale',      coalesce((select jsonb_agg(v order by n desc) from (select locale v, count(*) n from analytics_users where app_id = p_app and environment = p_env and locale is not null group by 1 order by 2 desc limit 30) x), '[]'),
    'props',       coalesce((select jsonb_object_agg(k, vals) from (
                      select k, jsonb_agg(v order by n desc) vals from (
                        select k, v, n, row_number() over (partition by k order by n desc) rn,
                               dense_rank() over (order by tot desc, k) kr
                        from (select e.key k, e.value #>> '{}' v, count(*) n, sum(count(*)) over (partition by e.key) tot
                              from analytics_users u, jsonb_each(u.props) e
                              where u.app_id = p_app and u.environment = p_env and jsonb_typeof(e.value) in ('string', 'number', 'boolean')
                              group by 1, 2) y) z
                      where rn <= 20 and kr <= 30 group by k) w), '{}')
  );
$$;
revoke all on function public.analytics_filter_options(uuid, text) from public, anon;
grant execute on function public.analytics_filter_options(uuid, text) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- saved segments, annotations, event definitions (owner-managed; the dashboard writes them directly)
create table if not exists public.analytics_segments (
  id         uuid primary key default gen_random_uuid(),
  app_id     uuid not null references public.analytics_apps(id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 60),
  filter     jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create table if not exists public.analytics_annotations (
  id         bigint generated always as identity primary key,
  app_id     uuid not null references public.analytics_apps(id) on delete cascade,
  day        date not null,
  label      text not null check (char_length(label) between 1 and 80),
  kind       text not null default 'note' check (kind in ('note', 'release', 'price', 'campaign')),
  created_at timestamptz not null default now()
);
create index if not exists analytics_annotations_app_day_idx on public.analytics_annotations (app_id, day);
create table if not exists public.analytics_event_defs (
  app_id  uuid not null references public.analytics_apps(id) on delete cascade,
  name    text not null,
  label   text check (label is null or char_length(label) <= 60),
  is_key  boolean not null default false,
  hidden  boolean not null default false,
  primary key (app_id, name)
);

do $$
declare t text;
begin
  foreach t in array array['analytics_segments', 'analytics_annotations', 'analytics_event_defs'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists %I on public.%I', t || '_owner', t);
    execute format($p$create policy %I on public.%I for all to authenticated
      using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = %I.app_id and a.owner_id = auth.uid()))
      with check (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = %I.app_id and a.owner_id = auth.uid()))$p$,
      t || '_owner', t, t, t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- rollups: one row per app/env/day, and one row per user per active day
create table if not exists public.analytics_daily_rollup (
  app_id       uuid not null references public.analytics_apps(id) on delete cascade,
  environment  text not null,
  day          date not null,
  active_users bigint not null default 0,
  new_users    bigint not null default 0,
  events       bigint not null default 0,
  primary key (app_id, environment, day)
);
create table if not exists public.analytics_user_days (
  app_id      uuid not null references public.analytics_apps(id) on delete cascade,
  environment text not null,
  user_id     uuid not null,
  day         date not null,
  primary key (app_id, environment, user_id, day)
);
create index if not exists analytics_user_days_day_idx on public.analytics_user_days (app_id, environment, day);
alter table public.analytics_daily_rollup enable row level security;
alter table public.analytics_user_days enable row level security;
drop policy if exists analytics_daily_rollup_owner on public.analytics_daily_rollup;
create policy analytics_daily_rollup_owner on public.analytics_daily_rollup for select to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_daily_rollup.app_id and a.owner_id = auth.uid()));
drop policy if exists analytics_user_days_owner on public.analytics_user_days;
create policy analytics_user_days_owner on public.analytics_user_days for select to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_user_days.app_id and a.owner_id = auth.uid()));

-- Live numbers for a range of days (also what the rollup is built from).
create or replace function public.analytics__daily_live(p_app uuid, p_env text, p_from date, p_to date, p_filter jsonb)
returns table (day date, active_users bigint, new_users bigint, events bigint)
language sql stable security invoker set search_path = public
as $$
  with act as (
    select e.created_at::date as d, count(distinct e.user_id) as au, count(*) as ev
    from analytics_events e
    where e.app_id = p_app and e.environment = p_env and e.created_at >= p_from and e.created_at < p_to + 1
      and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
    group by 1
  ), nu as (
    select u.first_seen::date as d, count(*) as n from analytics_users u
    where u.app_id = p_app and u.environment = p_env and u.first_seen >= p_from and u.first_seen < p_to + 1
      and (p_filter is null or u.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
    group by 1
  )
  select g::date, coalesce(act.au, 0), coalesce(nu.n, 0), coalesce(act.ev, 0)
  from generate_series(p_from, p_to, interval '1 day') g
  left join act on act.d = g::date left join nu on nu.d = g::date
  order by 1;
$$;
revoke all on function public.analytics__daily_live(uuid, text, date, date, jsonb) from public, anon;
grant execute on function public.analytics__daily_live(uuid, text, date, date, jsonb) to authenticated;

-- Rebuilds the last p_days days of rollups (late events from offline devices change past days a little), and fills
-- anything missing. Hourly by cron.
create or replace function public.analytics_refresh_rollups(p_days integer default 8)
returns void
language plpgsql security definer set search_path = public
as $$
declare a record; env text; v_from date; v_to date;
begin
  for a in select id, timezone from analytics_apps loop
    perform set_config('timezone', a.timezone, true);
    v_to := current_date; v_from := current_date - (greatest(p_days, 1) - 1);
    foreach env in array array['release', 'debug'] loop
      delete from analytics_daily_rollup where app_id = a.id and environment = env and day between v_from and v_to;
      insert into analytics_daily_rollup (app_id, environment, day, active_users, new_users, events)
        select a.id, env, l.day, l.active_users, l.new_users, l.events from analytics__daily_live(a.id, env, v_from, v_to, null) l;
      insert into analytics_user_days (app_id, environment, user_id, day)
        select distinct a.id, env, e.user_id, e.created_at::date from analytics_events e
        where e.app_id = a.id and e.environment = env and e.created_at >= v_from and e.created_at < v_to + 1
        on conflict do nothing;
    end loop;
  end loop;
  perform set_config('timezone', 'UTC', true);
end $$;
revoke all on function public.analytics_refresh_rollups(integer) from public, anon, authenticated;
grant execute on function public.analytics_refresh_rollups(integer) to service_role;

-- Full rebuild for one app (first fill, or after its time zone changed).
create or replace function public.analytics_rebuild_rollups(p_app uuid)
returns void
language plpgsql security definer set search_path = public
as $$
declare a record; env text; v_from date; v_to date;
begin
  select id, timezone into a from analytics_apps where id = p_app;
  if not found then return; end if;
  perform set_config('timezone', a.timezone, true);
  delete from analytics_daily_rollup where app_id = a.id;
  delete from analytics_user_days where app_id = a.id;
  foreach env in array array['release', 'debug'] loop
    select min(created_at)::date into v_from from analytics_events where app_id = a.id and environment = env;
    continue when v_from is null;
    v_to := current_date;
    insert into analytics_daily_rollup (app_id, environment, day, active_users, new_users, events)
      select a.id, env, l.day, l.active_users, l.new_users, l.events from analytics__daily_live(a.id, env, v_from, v_to, null) l;
    insert into analytics_user_days (app_id, environment, user_id, day)
      select distinct a.id, env, e.user_id, e.created_at::date from analytics_events e where e.app_id = a.id and e.environment = env;
  end loop;
  perform set_config('timezone', 'UTC', true);
end $$;
revoke all on function public.analytics_rebuild_rollups(uuid) from public, anon, authenticated;
grant execute on function public.analytics_rebuild_rollups(uuid) to service_role;

create or replace function public.analytics_rebuild_on_timezone() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.timezone is distinct from old.timezone then perform analytics_rebuild_rollups(new.id); end if;
  return new;
end $$;
drop trigger if exists analytics_apps_rebuild_tz on public.analytics_apps;
create trigger analytics_apps_rebuild_tz after update of timezone on public.analytics_apps
  for each row execute function public.analytics_rebuild_on_timezone();

-- Active (user, day) pairs from a date on: the rollup for settled days, live for the last two.
create or replace function public.analytics_active_days(p_app uuid, p_env text, p_from date, p_filter jsonb default null)
returns table (user_id uuid, d date)
language sql stable security invoker set search_path = public
as $$
  select x.user_id, x.d from (
    select ud.user_id, ud.day as d from analytics_user_days ud
    where ud.app_id = p_app and ud.environment = p_env and ud.day >= p_from and ud.day < current_date - 1
    union
    select e.user_id, e.created_at::date from analytics_events e
    where e.app_id = p_app and e.environment = p_env and e.created_at >= greatest(p_from, current_date - 1)
  ) x
  where p_filter is null or x.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f);
$$;
revoke all on function public.analytics_active_days(uuid, text, date, jsonb) from public, anon;
grant execute on function public.analytics_active_days(uuid, text, date, jsonb) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- reports (every one takes p_filter last). The old signatures are dropped: PostgREST cannot choose between overloads.
drop function if exists public.analytics_app_summary(uuid, text);
drop function if exists public.analytics_daily_stats(uuid, integer, text);
drop function if exists public.analytics_top_events(uuid, integer, text);
drop function if exists public.analytics_top_screens(uuid, integer, text);
drop function if exists public.analytics_funnel(uuid, text[], integer, text);
drop function if exists public.analytics_funnel_ordered(uuid, text[], integer, text, integer);
drop function if exists public.analytics_retention(uuid, integer, text);
drop function if exists public.analytics_stickiness(uuid, integer, text);
drop function if exists public.analytics_event_trend(uuid, text, integer, text);
drop function if exists public.analytics_event_props(uuid, text, integer, text);
drop function if exists public.analytics_event_breakdown(uuid, text, text, integer, text);
drop function if exists public.analytics_user_breakdown(uuid, text, integer, text);
drop function if exists public.analytics_revenue_summary(uuid, integer, text);
drop function if exists public.analytics_revenue_daily(uuid, integer, text);
drop function if exists public.analytics_revenue_by(uuid, text, integer, text);

create or replace function public.analytics_app_summary(p_app uuid, p_env text default 'release', p_filter jsonb default null)
returns table (total_users bigint, new_today bigint, dau bigint, wau bigint, mau bigint, events_today bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with u as (
    select * from analytics_users x where x.app_id = p_app and x.environment = p_env
      and (p_filter is null or x.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  )
  select (select count(*) from u),
         (select count(*) from u where first_seen >= date_trunc('day', now())),
         (select count(*) from u where last_seen >= now() - interval '1 day'),
         (select count(*) from u where last_seen >= now() - interval '7 days'),
         (select count(*) from u where last_seen >= now() - interval '30 days'),
         (select count(*) from analytics_events e where e.app_id = p_app and e.environment = p_env and e.created_at >= date_trunc('day', now())
            and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f)));
end $$;

create or replace function public.analytics_daily_stats(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (day date, active_users bigint, new_users bigint, events bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
declare v_from date; v_settled date;
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  v_from := current_date - (greatest(p_days, 1) - 1);
  if p_filter is not null then
    return query select * from analytics__daily_live(p_app, p_env, v_from, current_date, p_filter);
    return;
  end if;
  -- settled days from the rollup, the last two days live (late events, and the rollup runs hourly)
  v_settled := current_date - 2;
  return query
    with parts as (
      select r.day, r.active_users, r.new_users, r.events from analytics_daily_rollup r
        where r.app_id = p_app and r.environment = p_env and r.day >= v_from and r.day <= v_settled
      union all
      select l.day, l.active_users, l.new_users, l.events from analytics__daily_live(p_app, p_env, greatest(v_from, v_settled + 1), current_date, null) l
    )
    select g::date, coalesce(p.active_users, 0), coalesce(p.new_users, 0), coalesce(p.events, 0)
    from generate_series(v_from, current_date, interval '1 day') g left join parts p on p.day = g::date
    order by 1;
end $$;

create or replace function public.analytics_top_events(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (name text, total bigint, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  select e.name, count(*), count(distinct e.user_id) from analytics_events e
  where e.app_id = p_app and e.environment = p_env and e.created_at >= now() - make_interval(days => p_days)
    and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  group by e.name order by 2 desc limit 100;
end $$;

create or replace function public.analytics_top_screens(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (screen text, views bigint, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  select e.screen, count(*), count(distinct e.user_id) from analytics_events e
  where e.app_id = p_app and e.environment = p_env and e.name = 'screen_view' and e.screen is not null
    and e.created_at >= now() - make_interval(days => p_days)
    and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  group by e.screen order by 2 desc limit 100;
end $$;

create or replace function public.analytics_funnel(p_app uuid, p_steps text[], p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (step integer, name text, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  select s.ord::integer, s.n,
         (select count(distinct e.user_id) from analytics_events e
          where e.app_id = p_app and e.environment = p_env
            and (e.name = s.n or (e.name = 'screen_view' and e.screen = s.n))
            and e.created_at >= now() - make_interval(days => p_days)
            and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f)))
  from unnest(p_steps) with ordinality as s(n, ord)
  order by s.ord;
end $$;

-- Ordered funnel, per user: the furthest step each user reached (step N counts only after steps 1..N-1, in order, each
-- within p_window_hours of step 1). A step matches an event name or a screen name (via screen_view).
create or replace function public.analytics_funnel_reach(p_app uuid, p_steps text[], p_days integer default 30, p_env text default 'release',
                                                         p_window_hours integer default 168, p_filter jsonb default null)
returns table (user_id uuid, reached integer)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with recursive ev as (
    select e.id, e.user_id, e.created_at, e.name, e.screen from analytics_events e
    where e.app_id = p_app and e.environment = p_env and e.created_at >= now() - make_interval(days => p_days)
      and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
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
  select w.user_id, max(w.step)::integer from walk w group by w.user_id;
end $$;

create or replace function public.analytics_funnel_ordered(p_app uuid, p_steps text[], p_days integer default 30, p_env text default 'release',
                                                           p_window_hours integer default 168, p_filter jsonb default null)
returns table (step integer, name text, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  return query
  with r as (select * from analytics_funnel_reach(p_app, p_steps, p_days, p_env, p_window_hours, p_filter))
  select s.ord::integer, s.n, (select count(*) from r where r.reached >= s.ord)
  from unnest(p_steps) with ordinality as s(n, ord) order by s.ord;
end $$;

-- The same funnel split by a user attribute (the biggest groups only).
create or replace function public.analytics_funnel_breakdown(p_app uuid, p_steps text[], p_dim text, p_days integer default 30, p_env text default 'release',
                                                             p_window_hours integer default 168, p_filter jsonb default null)
returns table (label text, step integer, name text, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  return query
  with r as (select * from analytics_funnel_reach(p_app, p_steps, p_days, p_env, p_window_hours, p_filter)),
  lab as (
    select r.user_id, r.reached, coalesce(case p_dim
             when 'platform' then u.platform when 'country' then u.country when 'app_version' then u.app_version
             when 'os_version' then u.os_version when 'device_model' then u.device_model when 'locale' then u.locale
             when 'cohort_week' then to_char(date_trunc('week', u.first_seen), 'YYYY-MM-DD')
             when 'paying' then case when coalesce(u.revenue_usd, 0) > 0 then 'paying' else 'free' end end, 'unknown') as label
    from r join analytics_users u on u.app_id = p_app and u.environment = p_env and u.user_id = r.user_id
  ), top as (select l.label from lab l group by 1 order by count(*) desc limit 8)
  select l.label, s.ord::integer, s.n, count(*) filter (where l.reached >= s.ord)
  from lab l join top t on t.label = l.label cross join unnest(p_steps) with ordinality as s(n, ord)
  group by l.label, s.ord, s.n order by l.label, s.ord;
end $$;

-- Retention. p_event null = came back with any event. p_offsets are days since the first day; p_span is how many days
-- count as "back" from each offset (1 = exactly that day, 7 = that week, 3650 = on or after). p_cohort day | week.
create or replace function public.analytics_retention(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null,
                                                      p_event text default null, p_offsets integer[] default array[1, 3, 7, 14, 30],
                                                      p_span integer default 1, p_cohort text default 'day')
returns table (cohort_day date, size bigint, r1 bigint, r2 bigint, r3 bigint, r4 bigint, r5 bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
declare v_from date;
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  v_from := current_date - (greatest(p_days, 1) - 1);
  return query
  with cohort as (
    select u.user_id,
           case when p_cohort = 'week' then date_trunc('week', u.first_seen)::date else u.first_seen::date end as c0,
           u.first_seen::date as d0
    from analytics_users u
    where u.app_id = p_app and u.environment = p_env and u.first_seen >= v_from
      and (p_filter is null or u.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  ), act as (
    select distinct a.user_id, a.d from (
      select x.user_id, x.d from analytics_active_days(p_app, p_env, v_from, p_filter) x where p_event is null
      union
      select e.user_id, e.created_at::date from analytics_events e
      where p_event is not null and e.app_id = p_app and e.environment = p_env and e.created_at >= v_from
        and (e.name = p_event or (e.name = 'screen_view' and e.screen = p_event))
    ) a
  )
  select c.c0, count(distinct c.user_id),
         count(distinct c.user_id) filter (where a.d >= c.d0 + p_offsets[1] and a.d < c.d0 + p_offsets[1] + p_span),
         count(distinct c.user_id) filter (where a.d >= c.d0 + p_offsets[2] and a.d < c.d0 + p_offsets[2] + p_span),
         count(distinct c.user_id) filter (where a.d >= c.d0 + p_offsets[3] and a.d < c.d0 + p_offsets[3] + p_span),
         count(distinct c.user_id) filter (where a.d >= c.d0 + p_offsets[4] and a.d < c.d0 + p_offsets[4] + p_span),
         count(distinct c.user_id) filter (where a.d >= c.d0 + p_offsets[5] and a.d < c.d0 + p_offsets[5] + p_span)
  from cohort c left join act a on a.user_id = c.user_id
  group by c.c0 order by c.c0 desc;
end $$;

create or replace function public.analytics_stickiness(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (day date, dau bigint, wau bigint, mau bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with ev as (select x.user_id, x.d from analytics_active_days(p_app, p_env, current_date - (greatest(p_days, 1) - 1) - 29, p_filter) x)
  select g.day::date,
         (select count(distinct user_id) from ev where d = g.day::date),
         (select count(distinct user_id) from ev where d between g.day::date - 6 and g.day::date),
         (select count(distinct user_id) from ev where d between g.day::date - 29 and g.day::date)
  from generate_series(current_date - (greatest(p_days, 1) - 1), current_date, interval '1 day') g(day)
  order by 1;
end $$;

-- How many of the last 7 days each active user was active (1..7).
create or replace function public.analytics_frequency(p_app uuid, p_env text default 'release', p_filter jsonb default null)
returns table (days_active integer, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with per as (select x.user_id, count(distinct x.d)::integer as n from analytics_active_days(p_app, p_env, current_date - 6, p_filter) x group by 1)
  select g.n, count(per.user_id) from generate_series(1, 7) g(n) left join per on per.n = g.n group by g.n order by g.n;
end $$;

create or replace function public.analytics_event_trend(p_app uuid, p_name text, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (day date, total bigint, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with days as (select d::date as day from generate_series(current_date - (greatest(p_days, 1) - 1), current_date, interval '1 day') d),
  x as (
    select e.created_at::date as day, count(*) as n, count(distinct e.user_id) as u from analytics_events e
    where e.app_id = p_app and e.environment = p_env and e.created_at >= current_date - (greatest(p_days, 1) - 1)
      and (e.name = p_name or (e.name = 'screen_view' and e.screen = p_name))
      and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
    group by 1
  )
  select days.day, coalesce(x.n, 0), coalesce(x.u, 0) from days left join x using (day) order by days.day;
end $$;

create or replace function public.analytics_event_props(p_app uuid, p_name text, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (key text, events bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  select k.key, count(*) from analytics_events e, jsonb_object_keys(e.props) as k(key)
  where e.app_id = p_app and e.environment = p_env and e.name = p_name
    and e.created_at >= now() - make_interval(days => p_days)
    and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  group by k.key order by 2 desc limit 30;
end $$;

create or replace function public.analytics_event_breakdown(p_app uuid, p_name text, p_key text, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (value text, total bigint, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  select coalesce(e.props->>p_key, '(not set)'), count(*), count(distinct e.user_id)
  from analytics_events e
  where e.app_id = p_app and e.environment = p_env and e.name = p_name
    and e.created_at >= now() - make_interval(days => p_days)
    and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  group by 1 order by 2 desc limit 50;
end $$;

create or replace function public.analytics_user_breakdown(p_app uuid, p_dim text, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (label text, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  select coalesce(case p_dim
           when 'platform' then u.platform when 'app_version' then u.app_version when 'os_version' then u.os_version
           when 'country' then u.country when 'locale' then u.locale when 'device_model' then u.device_model end, 'unknown'),
         count(*)
  from analytics_users u
  where u.app_id = p_app and u.environment = p_env and u.last_seen >= now() - make_interval(days => p_days)
    and (p_filter is null or u.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  group by 1 order by 2 desc limit 30;
end $$;

create or replace function public.analytics_revenue_summary(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (revenue_usd numeric, refunds_usd numeric, purchases bigint, renewals bigint, trials bigint,
               paying_users bigint, total_users bigint, arpu numeric, arppu numeric, trial_to_paid_pct numeric,
               all_time_revenue_usd numeric)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with fu as (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f where p_filter is not null),
  ap as (
    select * from analytics_purchases x
    where x.app_id = p_app and x.environment = p_env and (p_filter is null or x.user_id in (select user_id from fu))
  ), p as (select * from ap where created_at >= now() - make_interval(days => p_days)),
  t as (
    select case when p_filter is null then (select count(*) from analytics_users where app_id = p_app and environment = p_env)
                else (select count(*) from fu) end as users
  ), trial_users as (
    select distinct user_id from p where kind = 'trial_started' and user_id is not null
  ), converted as (
    select distinct tu.user_id from trial_users tu
    join ap x on x.user_id = tu.user_id and x.kind in ('purchase', 'renewal') and x.amount_usd > 0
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
    (select coalesce(sum(amount_usd) filter (where kind in ('purchase','renewal')), 0) - coalesce(sum(amount_usd) filter (where kind = 'refund'), 0) from ap)
  from p;
end $$;

create or replace function public.analytics_revenue_daily(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (day date, revenue_usd numeric, purchases bigint, new_payers bigint, trials bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with days as (
    select d::date as day from generate_series(current_date - (greatest(p_days, 1) - 1), current_date, interval '1 day') d
  ), r as (
    select x.created_at::date as day,
           sum(x.amount_usd) filter (where x.kind in ('purchase','renewal')) - coalesce(sum(x.amount_usd) filter (where x.kind = 'refund'), 0) as rev,
           count(*) filter (where x.kind in ('purchase','renewal')) as n,
           count(*) filter (where x.kind = 'trial_started') as tr
    from analytics_purchases x
    where x.app_id = p_app and x.environment = p_env and x.created_at >= current_date - (greatest(p_days, 1) - 1)
      and (p_filter is null or x.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
    group by 1
  ), np as (
    select u.first_purchase_at::date as day, count(*) as n from analytics_users u
    where u.app_id = p_app and u.environment = p_env and u.first_purchase_at >= current_date - (greatest(p_days, 1) - 1)
      and (p_filter is null or u.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
    group by 1
  )
  select days.day, coalesce(r.rev, 0), coalesce(r.n, 0), coalesce(np.n, 0), coalesce(r.tr, 0)
  from days left join r using (day) left join np using (day) order by days.day;
end $$;

create or replace function public.analytics_revenue_by(p_app uuid, p_dim text, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (label text, revenue_usd numeric, purchases bigint, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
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
    and (p_filter is null or p.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  group by 1 order by 2 desc nulls last limit 50;
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- conversion
-- How long new users take to reach the paywall and to buy (seconds since their first launch).
create or replace function public.analytics_conversion_times(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null,
                                                             p_paywall text default 'paywall_shown', p_buy text[] default array['purchase', 'trial_started'])
returns table (metric text, users bigint, p50_seconds numeric, p90_seconds numeric)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with c as (
    select u.user_id, u.first_seen from analytics_users u
    where u.app_id = p_app and u.environment = p_env and u.first_seen >= now() - make_interval(days => p_days)
      and (p_filter is null or u.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  ), pw as (
    select c.user_id, extract(epoch from min(e.created_at) - c.first_seen) as s
    from c join analytics_events e on e.app_id = p_app and e.environment = p_env and e.user_id = c.user_id and e.name = p_paywall and e.created_at >= c.first_seen
    group by c.user_id, c.first_seen
  ), buy as (
    select c.user_id, extract(epoch from min(e.created_at) - c.first_seen) as s
    from c join analytics_events e on e.app_id = p_app and e.environment = p_env and e.user_id = c.user_id and e.name = any(p_buy) and e.created_at >= c.first_seen
    group by c.user_id, c.first_seen
  )
  select 'to_paywall'::text, count(*), (percentile_cont(0.5) within group (order by s))::numeric, (percentile_cont(0.9) within group (order by s))::numeric from pw
  union all
  select 'to_purchase'::text, count(*), (percentile_cont(0.5) within group (order by s))::numeric, (percentile_cont(0.9) within group (order by s))::numeric from buy;
end $$;

-- What users who saw the paywall but never bought did right after it.
create or replace function public.analytics_paywall_exits(p_app uuid, p_days integer default 30, p_env text default 'release', p_filter jsonb default null,
                                                          p_paywall text default 'paywall_shown', p_buy text[] default array['purchase', 'trial_started'])
returns table (next_step text, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with ev as (
    select e.id, e.user_id, e.created_at, e.name, e.screen from analytics_events e
    where e.app_id = p_app and e.environment = p_env and e.created_at >= now() - make_interval(days => p_days)
      and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  ), saw as (
    select distinct on (user_id) user_id, created_at, id from ev where name = p_paywall order by user_id, created_at, id
  ), lost as (
    select s.* from saw s where not exists (select 1 from ev b where b.user_id = s.user_id and b.name = any(p_buy))
  )
  select coalesce(n.step, '(no further activity)'), count(*) from lost l
  left join lateral (
    select case when e.name = 'screen_view' then 'screen: ' || coalesce(e.screen, '?') else e.name end as step
    from ev e where e.user_id = l.user_id and (e.created_at, e.id) > (l.created_at, l.id) order by e.created_at, e.id limit 1
  ) n on true
  group by 1 order by 2 desc limit 12;
end $$;

-- What users do right after an event (their next event within 30 minutes of the first time they did it).
create or replace function public.analytics_paths(p_app uuid, p_event text, p_days integer default 30, p_env text default 'release', p_filter jsonb default null)
returns table (next_step text, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  p_filter := nullif(p_filter, '{}'::jsonb);
  return query
  with ev as (
    select e.id, e.user_id, e.created_at, e.name, e.screen from analytics_events e
    where e.app_id = p_app and e.environment = p_env and e.created_at >= now() - make_interval(days => p_days)
      and (p_filter is null or e.user_id in (select f.user_id from analytics_filtered_users(p_app, p_env, p_filter) f))
  ), first as (
    select distinct on (user_id) user_id, created_at, id from ev
    where name = p_event or (name = 'screen_view' and screen = p_event) order by user_id, created_at, id
  )
  select coalesce(n.step, '(nothing within 30 min)'), count(*) from first f
  left join lateral (
    select case when e.name = 'screen_view' then 'screen: ' || coalesce(e.screen, '?') else e.name end as step
    from ev e where e.user_id = f.user_id and (e.created_at, e.id) > (f.created_at, f.id)
      and e.created_at <= f.created_at + interval '30 minutes' order by e.created_at, e.id limit 1
  ) n on true
  group by 1 order by 2 desc limit 15;
end $$;

-- When each app version first showed up: automatic "release" markers for the charts.
create or replace function public.analytics_version_releases(p_app uuid, p_env text default 'release')
returns table (app_version text, day date, users bigint)
language plpgsql stable security invoker set search_path = public
as $$
#variable_conflict use_column
begin
  perform analytics_use_tz(p_app);
  return query
  select u.app_version, min(u.first_seen)::date, count(*) from analytics_users u
  where u.app_id = p_app and u.environment = p_env and u.app_version is not null
  group by u.app_version order by min(u.first_seen) desc limit 30;
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'analytics_app_summary(uuid, text, jsonb)', 'analytics_daily_stats(uuid, integer, text, jsonb)', 'analytics_top_events(uuid, integer, text, jsonb)',
    'analytics_top_screens(uuid, integer, text, jsonb)', 'analytics_funnel(uuid, text[], integer, text, jsonb)',
    'analytics_funnel_reach(uuid, text[], integer, text, integer, jsonb)', 'analytics_funnel_ordered(uuid, text[], integer, text, integer, jsonb)',
    'analytics_funnel_breakdown(uuid, text[], text, integer, text, integer, jsonb)',
    'analytics_retention(uuid, integer, text, jsonb, text, integer[], integer, text)', 'analytics_stickiness(uuid, integer, text, jsonb)',
    'analytics_frequency(uuid, text, jsonb)', 'analytics_event_trend(uuid, text, integer, text, jsonb)', 'analytics_event_props(uuid, text, integer, text, jsonb)',
    'analytics_event_breakdown(uuid, text, text, integer, text, jsonb)', 'analytics_user_breakdown(uuid, text, integer, text, jsonb)',
    'analytics_revenue_summary(uuid, integer, text, jsonb)', 'analytics_revenue_daily(uuid, integer, text, jsonb)', 'analytics_revenue_by(uuid, text, integer, text, jsonb)',
    'analytics_conversion_times(uuid, integer, text, jsonb, text, text[])', 'analytics_paywall_exits(uuid, integer, text, jsonb, text, text[])',
    'analytics_paths(uuid, text, integer, text, jsonb)', 'analytics_version_releases(uuid, text)'
  ] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- fill the rollups now, then keep them fresh hourly
select public.analytics_rebuild_rollups(id) from public.analytics_apps;
select cron.schedule('analytics-refresh-rollups', '7 * * * *', $cron$select public.analytics_refresh_rollups(8)$cron$);
