-- Smallharbor Analytics. Everything is prefixed analytics_ so it can live in a shared
-- Supabase project next to another app. Auth settings are NOT touched: access is
-- controlled by the analytics_admins table (only listed users can see or create anything).

create table public.analytics_admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);
alter table public.analytics_admins enable row level security;
-- no policies: nobody reads/writes it through the API; manage it with SQL.

create or replace function public.analytics_is_admin() returns boolean
language sql stable security definer set search_path = public
as $$ select exists (select 1 from public.analytics_admins where user_id = auth.uid()) $$;
revoke all on function public.analytics_is_admin() from public, anon;
grant execute on function public.analytics_is_admin() to authenticated;

create table public.analytics_apps (
  id          uuid primary key default gen_random_uuid(),
  owner_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  name        text not null check (char_length(name) between 1 and 80),
  -- Public identifier embedded in the mobile app. Not a secret: it can only write events.
  app_key     text not null unique default ('shk_' || replace(gen_random_uuid()::text, '-', '')),
  created_at  timestamptz not null default now()
);

create table public.analytics_users (
  app_id         uuid not null references public.analytics_apps(id) on delete cascade,
  user_id        uuid not null,                       -- generated on device
  first_seen     timestamptz not null default now(),
  last_seen      timestamptz not null default now(),
  platform       text,
  os_version     text,
  app_version    text,
  device_model   text,
  locale         text,
  country        text,
  session_count  integer not null default 0,
  props          jsonb not null default '{}'::jsonb,  -- custom user properties
  primary key (app_id, user_id)
);
create index analytics_users_last_seen_idx on public.analytics_users (app_id, last_seen desc);
create index analytics_users_first_seen_idx on public.analytics_users (app_id, first_seen desc);

create table public.analytics_events (
  id          bigint generated always as identity primary key,
  app_id      uuid not null references public.analytics_apps(id) on delete cascade,
  user_id     uuid not null,
  name        text not null,
  screen      text,
  session_id  text,
  props       jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now()
);
create index analytics_events_app_time_idx  on public.analytics_events (app_id, created_at desc);
create index analytics_events_app_name_idx  on public.analytics_events (app_id, name, created_at desc);
create index analytics_events_user_time_idx on public.analytics_events (app_id, user_id, created_at desc);

alter table public.analytics_apps   enable row level security;
alter table public.analytics_users  enable row level security;
alter table public.analytics_events enable row level security;

create policy analytics_apps_owner_all on public.analytics_apps
  for all to authenticated
  using (owner_id = auth.uid() and public.analytics_is_admin())
  with check (owner_id = auth.uid() and public.analytics_is_admin());

create policy analytics_users_owner_read on public.analytics_users
  for select to authenticated
  using (public.analytics_is_admin() and exists (
    select 1 from public.analytics_apps a where a.id = analytics_users.app_id and a.owner_id = auth.uid()));

create policy analytics_events_owner_read on public.analytics_events
  for select to authenticated
  using (public.analytics_is_admin() and exists (
    select 1 from public.analytics_apps a where a.id = analytics_events.app_id and a.owner_id = auth.uid()));

-- ---------------------------------------------------------------------------
-- Ingest: called only by the edge function (service role).
-- ---------------------------------------------------------------------------
create or replace function public.analytics_ingest_batch(
  p_app_id uuid, p_user jsonb, p_events jsonb, p_country text
) returns integer
language plpgsql security definer set search_path = public
as $$
declare
  v_user uuid := (p_user->>'id')::uuid;
  v_count integer;
  v_sessions integer;
begin
  select count(*) into v_sessions
  from jsonb_array_elements(p_events) e where e->>'name' = 'session_start';

  insert into public.analytics_users as u (app_id, user_id, platform, os_version, app_version,
                                 device_model, locale, country, session_count, props)
  values (p_app_id, v_user, p_user->>'platform', p_user->>'osVersion', p_user->>'appVersion',
          p_user->>'deviceModel', p_user->>'locale', p_country, v_sessions,
          coalesce(p_user->'props', '{}'::jsonb))
  on conflict (app_id, user_id) do update set
    last_seen     = now(),
    platform      = coalesce(excluded.platform, u.platform),
    os_version    = coalesce(excluded.os_version, u.os_version),
    app_version   = coalesce(excluded.app_version, u.app_version),
    device_model  = coalesce(excluded.device_model, u.device_model),
    locale        = coalesce(excluded.locale, u.locale),
    country       = coalesce(excluded.country, u.country),
    session_count = u.session_count + v_sessions,
    props         = u.props || excluded.props;

  insert into public.analytics_events (app_id, user_id, name, screen, session_id, props, created_at)
  select p_app_id, v_user,
         left(e->>'name', 64),
         left(e->>'screen', 128),
         left(e->>'sessionId', 64),
         case when jsonb_typeof(e->'props') = 'object' then e->'props' else '{}'::jsonb end,
         case when (e->>'ts')::timestamptz between now() - interval '7 days' and now() + interval '5 minutes'
              then (e->>'ts')::timestamptz else now() end
  from jsonb_array_elements(p_events) e
  where coalesce(e->>'name', '') <> '';

  get diagnostics v_count = row_count;
  return v_count;
end $$;
revoke all on function public.analytics_ingest_batch(uuid, jsonb, jsonb, text) from public, anon, authenticated;
grant execute on function public.analytics_ingest_batch(uuid, jsonb, jsonb, text) to service_role;

-- ---------------------------------------------------------------------------
-- Dashboard queries (security invoker => RLS applies).
-- ---------------------------------------------------------------------------
create or replace function public.analytics_app_summary(p_app uuid)
returns table (total_users bigint, new_today bigint, dau bigint, wau bigint, mau bigint, events_today bigint)
language sql stable security invoker set search_path = public
as $$
  select
    (select count(*) from analytics_users where app_id = p_app),
    (select count(*) from analytics_users where app_id = p_app and first_seen >= date_trunc('day', now())),
    (select count(*) from analytics_users where app_id = p_app and last_seen >= now() - interval '1 day'),
    (select count(*) from analytics_users where app_id = p_app and last_seen >= now() - interval '7 days'),
    (select count(*) from analytics_users where app_id = p_app and last_seen >= now() - interval '30 days'),
    (select count(*) from analytics_events where app_id = p_app and created_at >= date_trunc('day', now()));
$$;

create or replace function public.analytics_daily_stats(p_app uuid, p_days integer default 30)
returns table (day date, active_users bigint, new_users bigint, events bigint)
language sql stable security invoker set search_path = public
as $$
  with days as (
    select d::date as day from generate_series(
      (current_date - (p_days - 1)), current_date, interval '1 day') d
  ), act as (
    select created_at::date as day, count(distinct user_id) as au, count(*) as ev
    from analytics_events where app_id = p_app and created_at >= current_date - (p_days - 1)
    group by 1
  ), nu as (
    select first_seen::date as day, count(*) as n
    from analytics_users where app_id = p_app and first_seen >= current_date - (p_days - 1)
    group by 1
  )
  select days.day, coalesce(act.au, 0), coalesce(nu.n, 0), coalesce(act.ev, 0)
  from days left join act using (day) left join nu using (day)
  order by days.day;
$$;

create or replace function public.analytics_top_events(p_app uuid, p_days integer default 30)
returns table (name text, total bigint, users bigint)
language sql stable security invoker set search_path = public
as $$
  select name, count(*), count(distinct user_id)
  from analytics_events where app_id = p_app and created_at >= now() - make_interval(days => p_days)
  group by name order by 2 desc limit 100;
$$;

-- Funnel: distinct users who reached each step. A step matches a custom event name or a
-- screen name (screen_view events), e.g. 'onboarding_1', 'paywall'.
create or replace function public.analytics_funnel(p_app uuid, p_steps text[], p_days integer default 30)
returns table (step integer, name text, users bigint)
language sql stable security invoker set search_path = public
as $$
  select s.ord::integer, s.n,
         (select count(distinct user_id) from analytics_events e
          where e.app_id = p_app
            and (e.name = s.n or (e.name = 'screen_view' and e.screen = s.n))
            and e.created_at >= now() - make_interval(days => p_days))
  from unnest(p_steps) with ordinality as s(n, ord)
  order by s.ord;
$$;

create or replace function public.analytics_top_screens(p_app uuid, p_days integer default 30)
returns table (screen text, views bigint, users bigint)
language sql stable security invoker set search_path = public
as $$
  select screen, count(*), count(distinct user_id)
  from analytics_events where app_id = p_app and name = 'screen_view' and screen is not null
    and created_at >= now() - make_interval(days => p_days)
  group by screen order by 2 desc limit 100;
$$;

-- Housekeeping: delete raw events older than N days (user rows are kept).
create or replace function public.analytics_prune_events(p_keep_days integer default 180)
returns bigint language plpgsql security definer set search_path = public
as $$
declare n bigint;
begin
  delete from analytics_events where created_at < now() - make_interval(days => p_keep_days);
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function public.analytics_prune_events(integer) from public, anon, authenticated;
grant execute on function public.analytics_prune_events(integer) to service_role;
