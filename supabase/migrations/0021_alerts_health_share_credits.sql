-- 0021: alerts and weekly digest (webhook delivery), SDK/data health, read-only share links, credit insights.
-- Touches analytics_* objects only. Webhooks go out through pg_net (already installed on Supabase projects).

-- ---------------------------------------------------------------------------------------------------------------
-- data health: is the SDK still sending, and what is it sending from
create or replace function public.analytics_sdk_health(p_app uuid, p_env text default 'release')
returns jsonb
language plpgsql stable security invoker set search_path = public
as $$
declare r jsonb;
begin
  perform analytics_use_tz(p_app);
  select jsonb_build_object(
    'last_event_at', (select max(created_at) from analytics_events where app_id = p_app and environment = p_env),
    'events_1h',     (select count(*) from analytics_events where app_id = p_app and environment = p_env and created_at >= now() - interval '1 hour'),
    'events_24h',    (select count(*) from analytics_events where app_id = p_app and environment = p_env and created_at >= now() - interval '24 hours'),
    'events_prev_24h', (select count(*) from analytics_events where app_id = p_app and environment = p_env and created_at >= now() - interval '48 hours' and created_at < now() - interval '24 hours'),
    'active_24h',    (select count(distinct user_id) from analytics_events where app_id = p_app and environment = p_env and created_at >= now() - interval '24 hours'),
    'silent_hours',  (select count(*) from generate_series(date_trunc('hour', now()) - interval '23 hours', date_trunc('hour', now()), interval '1 hour') h
                      where not exists (select 1 from analytics_events e where e.app_id = p_app and e.environment = p_env
                                        and e.created_at >= h and e.created_at < h + interval '1 hour')),
    'versions',      coalesce((select jsonb_agg(jsonb_build_object('version', v, 'users', n, 'last_seen', ls) order by n desc)
                               from (select coalesce(app_version, 'unknown') v, count(*) n, max(last_seen) ls from analytics_users
                                     where app_id = p_app and environment = p_env and last_seen >= now() - interval '7 days' group by 1 order by 2 desc limit 8) x), '[]'),
    'platforms',     coalesce((select jsonb_agg(jsonb_build_object('platform', v, 'users', n) order by n desc)
                               from (select coalesce(platform, 'unknown') v, count(*) n from analytics_users
                                     where app_id = p_app and environment = p_env and last_seen >= now() - interval '7 days' group by 1) x), '[]'),
    'events_without_user_activity', (select count(*) from analytics_events e where e.app_id = p_app and e.environment = p_env
                                       and e.created_at >= now() - interval '24 hours' and not exists (select 1 from analytics_users u where u.app_id = e.app_id and u.environment = e.environment and u.user_id = e.user_id))
  ) into r;
  return r;
end $$;
revoke all on function public.analytics_sdk_health(uuid, text) from public, anon;
grant execute on function public.analytics_sdk_health(uuid, text) to authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- alerts
create table if not exists public.analytics_alert_rules (
  id             uuid primary key default gen_random_uuid(),
  app_id         uuid not null references public.analytics_apps(id) on delete cascade,
  name           text not null check (char_length(name) between 1 and 80),
  metric         text not null check (metric in ('no_events', 'active_users_drop', 'new_users_drop', 'revenue_drop', 'refunds_over', 'paywall_conversion_drop', 'digest')),
  threshold      numeric not null default 0,
  window_days    integer not null default 1 check (window_days between 1 and 30),
  environment    text not null default 'release' check (environment in ('debug', 'release')),
  webhook_url    text check (webhook_url is null or (webhook_url ~ '^https://[^/]+' and char_length(webhook_url) <= 500)),
  cooldown_hours integer not null default 24 check (cooldown_hours between 1 and 720),
  enabled        boolean not null default true,
  last_fired_at  timestamptz,
  created_at     timestamptz not null default now()
);
create table if not exists public.analytics_alert_events (
  id        bigint generated always as identity primary key,
  app_id    uuid not null references public.analytics_apps(id) on delete cascade,
  rule_id   uuid references public.analytics_alert_rules(id) on delete set null,
  rule_name text not null,
  metric    text not null,
  message   text not null,
  value     numeric,
  previous  numeric,
  delivery  text not null default 'none',   -- none | queued | failed
  seen      boolean not null default false,
  fired_at  timestamptz not null default now()
);
create index if not exists analytics_alert_events_app_idx on public.analytics_alert_events (app_id, fired_at desc);

-- webhooks must be public https addresses: not this machine, not a private network, not cloud metadata
create or replace function public.analytics_check_webhook() returns trigger
language plpgsql as $$
declare h text;
begin
  if new.webhook_url is null then return new; end if;
  h := lower(substring(new.webhook_url from '^https://([^/:?#]+)'));
  if h is null or h in ('localhost', 'metadata.google.internal') or h ~ '^(127\.|10\.|192\.168\.|169\.254\.|0\.|172\.(1[6-9]|2[0-9]|3[01])\.)' or h ~ '\.(internal|local|localhost)$' or h ~ '^\[' then
    raise exception 'webhook address not allowed' using errcode = '22023';
  end if;
  return new;
end $$;
drop trigger if exists analytics_alert_rules_check on public.analytics_alert_rules;
create trigger analytics_alert_rules_check before insert or update of webhook_url on public.analytics_alert_rules
  for each row execute function public.analytics_check_webhook();

alter table public.analytics_alert_rules enable row level security;
alter table public.analytics_alert_events enable row level security;
drop policy if exists analytics_alert_rules_owner on public.analytics_alert_rules;
create policy analytics_alert_rules_owner on public.analytics_alert_rules for all to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_alert_rules.app_id and a.owner_id = auth.uid()))
  with check (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_alert_rules.app_id and a.owner_id = auth.uid()));
drop policy if exists analytics_alert_events_owner on public.analytics_alert_events;
create policy analytics_alert_events_owner on public.analytics_alert_events for all to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_alert_events.app_id and a.owner_id = auth.uid()))
  with check (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_alert_events.app_id and a.owner_id = auth.uid()));

-- One number for a time window.
create or replace function public.analytics__metric(p_app uuid, p_env text, p_metric text, p_from timestamptz, p_to timestamptz) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare v numeric;
begin
  if p_metric = 'active_users_drop' then
    select count(distinct user_id) into v from analytics_events where app_id = p_app and environment = p_env and created_at >= p_from and created_at < p_to;
  elsif p_metric = 'new_users_drop' then
    select count(*) into v from analytics_users where app_id = p_app and environment = p_env and first_seen >= p_from and first_seen < p_to;
  elsif p_metric = 'revenue_drop' then
    select coalesce(sum(amount_usd) filter (where kind in ('purchase', 'renewal')), 0) - coalesce(sum(amount_usd) filter (where kind = 'refund'), 0) into v
      from analytics_purchases where app_id = p_app and environment = p_env and created_at >= p_from and created_at < p_to;
  elsif p_metric = 'refunds_over' then
    select count(*) into v from analytics_purchases where app_id = p_app and environment = p_env and kind = 'refund' and created_at >= p_from and created_at < p_to;
  elsif p_metric = 'paywall_conversion_drop' then
    select round(100.0 * count(distinct b.user_id) / nullif(count(distinct w.user_id), 0), 2) into v
      from analytics_events w
      left join analytics_events b on b.app_id = w.app_id and b.environment = w.environment and b.user_id = w.user_id
           and b.name in ('purchase', 'trial_started') and b.created_at >= w.created_at and b.created_at < p_to
      where w.app_id = p_app and w.environment = p_env and w.name = 'paywall_shown' and w.created_at >= p_from and w.created_at < p_to;
  end if;
  return coalesce(v, 0);
end $$;
revoke all on function public.analytics__metric(uuid, text, text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function public.analytics__metric(uuid, text, text, timestamptz, timestamptz) to service_role;

-- Whether a rule is breached right now, and why. Called by the hourly job and by the dashboard's "test" button.
create or replace function public.analytics_alert_check(p_rule uuid)
returns table (breached boolean, value numeric, previous numeric, message text)
language plpgsql stable security definer set search_path = public
as $$
declare r analytics_alert_rules%rowtype; v_app text; cur numeric; prev numeric; w interval; pct numeric; last_ev timestamptz; had_prior boolean;
begin
  select * into r from analytics_alert_rules where id = p_rule;
  if not found then return; end if;
  if auth.uid() is not null and not (public.analytics_is_admin() and exists (select 1 from analytics_apps a where a.id = r.app_id and a.owner_id = auth.uid())) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  select name into v_app from analytics_apps where id = r.app_id;
  perform analytics_use_tz(r.app_id);
  w := make_interval(days => r.window_days);

  if r.metric = 'no_events' then
    select max(created_at) into last_ev from analytics_events where app_id = r.app_id and environment = r.environment;
    select exists (select 1 from analytics_events where app_id = r.app_id and environment = r.environment and created_at >= now() - interval '7 days' - make_interval(hours => r.threshold::int)
                     and created_at < now() - make_interval(hours => r.threshold::int)) into had_prior;
    return query select (had_prior and (last_ev is null or last_ev < now() - make_interval(hours => r.threshold::int))), 0::numeric, 0::numeric,
      format('%s: no events received for %s hours (last one %s). Is the SDK still sending?', v_app, r.threshold::int, coalesce(to_char(last_ev at time zone 'UTC', 'YYYY-MM-DD HH24:MI "UTC"'), 'never'));
  elsif r.metric = 'refunds_over' then
    cur := analytics__metric(r.app_id, r.environment, 'refunds_over', now() - w, clock_timestamp());
    return query select cur >= r.threshold, cur, 0::numeric, format('%s: %s refund(s) in the last %s day(s) (limit %s).', v_app, cur::int, r.window_days, r.threshold::int);
  elsif r.metric = 'digest' then
    return query select true, 0::numeric, 0::numeric, public.analytics__digest_text(r.app_id, r.environment);
  else
    cur  := analytics__metric(r.app_id, r.environment, r.metric, now() - w, clock_timestamp());
    prev := analytics__metric(r.app_id, r.environment, r.metric, now() - 2 * w, now() - w);
    pct := case when prev > 0 then round(100.0 * (prev - cur) / prev, 1) else 0 end;
    return query select prev > 0 and pct >= r.threshold, cur, prev,
      format('%s: %s fell %s%% (%s now vs %s in the previous %s day(s); alert at %s%%).',
             v_app, replace(replace(r.metric, '_drop', ''), '_', ' '), pct, round(cur, 2), round(prev, 2), r.window_days, r.threshold);
  end if;
end $$;
revoke all on function public.analytics_alert_check(uuid) from public, anon;
grant execute on function public.analytics_alert_check(uuid) to authenticated, service_role;

create or replace function public.analytics__digest_text(p_app uuid, p_env text) returns text
language plpgsql stable security definer set search_path = public as $$
declare n text; nu numeric; nup numeric; rv numeric; rvp numeric; au numeric; subs numeric;
begin
  select name into n from analytics_apps where id = p_app;
  nu  := analytics__metric(p_app, p_env, 'new_users_drop', now() - interval '7 days', clock_timestamp());
  nup := analytics__metric(p_app, p_env, 'new_users_drop', now() - interval '14 days', now() - interval '7 days');
  rv  := analytics__metric(p_app, p_env, 'revenue_drop', now() - interval '7 days', clock_timestamp());
  rvp := analytics__metric(p_app, p_env, 'revenue_drop', now() - interval '14 days', now() - interval '7 days');
  au  := analytics__metric(p_app, p_env, 'active_users_drop', now() - interval '7 days', clock_timestamp());
  select count(*) into subs from analytics_subscriptions where app_id = p_app and environment = p_env and status = 'active' and lower(coalesce(period, '')) <> 'lifetime';
  return format('%s, last 7 days: %s active users, %s new users (%s), net revenue $%s (%s), %s active subscribers.',
    n, au::int, nu::int, case when nup > 0 then to_char(round(100.0 * (nu - nup) / nup), 'FMSG999') || '% vs previous week' else 'no prior week' end,
    round(rv, 2), case when rvp > 0 then to_char(round(100.0 * (rv - rvp) / rvp), 'FMSG999') || '% vs previous week' else 'no prior week' end, subs::int);
end $$;
revoke all on function public.analytics__digest_text(uuid, text) from public, anon, authenticated;
grant execute on function public.analytics__digest_text(uuid, text) to service_role;

-- Sends a message to a rule's webhook. Slack / Discord / Zapier style JSON; ntfy topics (https://ntfy.sh/<topic>) get a push.
create or replace function public.analytics__deliver(p_url text, p_title text, p_message text) returns boolean
language plpgsql security definer set search_path = public as $$
declare m text[];
begin
  if p_url is null then return false; end if;
  m := regexp_match(p_url, '^https://([^/]*ntfy[^/]*)/([^/?#]+)$');
  if m is not null then
    perform net.http_post(url := 'https://' || m[1] || '/', body := jsonb_build_object('topic', m[2], 'title', p_title, 'message', p_message),
                          headers := '{"Content-Type": "application/json"}'::jsonb);
  else
    perform net.http_post(url := p_url, body := jsonb_build_object('text', p_message, 'content', p_message, 'message', p_message, 'title', p_title),
                          headers := '{"Content-Type": "application/json"}'::jsonb);
  end if;
  return true;
exception when others then
  return false;
end $$;
revoke all on function public.analytics__deliver(text, text, text) from public, anon, authenticated;
grant execute on function public.analytics__deliver(text, text, text) to service_role;

-- Hourly: fire the rules that are breached (and not in their cooldown). The digest goes out Mondays at 08:00 in the app's zone.
create or replace function public.analytics_alerts_evaluate() returns integer
language plpgsql security definer set search_path = public as $$
declare r record; c record; fired integer := 0; v_tz text; local_now timestamp; due boolean; ok boolean;
begin
  for r in select * from analytics_alert_rules where enabled loop
    select timezone into v_tz from analytics_apps where id = r.app_id;
    local_now := now() at time zone coalesce(v_tz, 'UTC');
    if r.metric = 'digest' then
      due := extract(isodow from local_now) = 1 and extract(hour from local_now) = 8 and (r.last_fired_at is null or r.last_fired_at < now() - interval '6 days');
    else
      due := r.last_fired_at is null or r.last_fired_at < now() - make_interval(hours => r.cooldown_hours);
    end if;
    continue when not due;
    select * into c from analytics_alert_check(r.id);
    continue when c.breached is not true;
    ok := analytics__deliver(r.webhook_url, r.name, c.message);
    insert into analytics_alert_events (app_id, rule_id, rule_name, metric, message, value, previous, delivery)
      values (r.app_id, r.id, r.name, r.metric, c.message, c.value, c.previous, case when r.webhook_url is null then 'none' when ok then 'queued' else 'failed' end);
    update analytics_alert_rules set last_fired_at = now() where id = r.id;
    fired := fired + 1;
  end loop;
  return fired;
end $$;
revoke all on function public.analytics_alerts_evaluate() from public, anon, authenticated;
grant execute on function public.analytics_alerts_evaluate() to service_role;

-- "Send a test message" button: delivers to the rule's webhook now.
create or replace function public.analytics_alert_test(p_rule uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare r analytics_alert_rules%rowtype;
begin
  select * into r from analytics_alert_rules where id = p_rule;
  if not found or not (public.analytics_is_admin() and exists (select 1 from analytics_apps a where a.id = r.app_id and a.owner_id = auth.uid())) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  return analytics__deliver(r.webhook_url, r.name, 'Test from Smallharbor Analytics: alerts for "' || r.name || '" will arrive here.');
end $$;
revoke all on function public.analytics_alert_test(uuid) from public, anon;
grant execute on function public.analytics_alert_test(uuid) to authenticated;

select cron.schedule('analytics-alerts', '20 * * * *', $cron$select public.analytics_alerts_evaluate()$cron$);

-- ---------------------------------------------------------------------------------------------------------------
-- read-only share links: aggregate numbers only, no user ids, behind a secret token
create table if not exists public.analytics_share_links (
  id             uuid primary key default gen_random_uuid(),
  app_id         uuid not null references public.analytics_apps(id) on delete cascade,
  name           text not null check (char_length(name) between 1 and 60),
  token_hash     text not null unique,
  created_at     timestamptz not null default now(),
  expires_at     timestamptz,
  revoked_at     timestamptz,
  last_viewed_at timestamptz
);
alter table public.analytics_share_links enable row level security;
drop policy if exists analytics_share_links_owner_read on public.analytics_share_links;
create policy analytics_share_links_owner_read on public.analytics_share_links for select to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_share_links.app_id and a.owner_id = auth.uid()));

create or replace function public.analytics_create_share_link(p_app uuid, p_name text, p_days integer default null) returns text
language plpgsql security definer set search_path = public as $$
declare tok text := 'shl_' || replace(gen_random_uuid()::text, '-', '');
begin
  if not (public.analytics_is_admin() and exists (select 1 from analytics_apps a where a.id = p_app and a.owner_id = auth.uid())) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  insert into analytics_share_links (app_id, name, token_hash, expires_at)
    values (p_app, left(coalesce(nullif(trim(p_name), ''), 'Shared link'), 60), encode(sha256(convert_to(tok, 'utf8')), 'hex'),
            case when p_days is null then null else now() + make_interval(days => p_days) end);
  return tok;
end $$;
revoke all on function public.analytics_create_share_link(uuid, text, integer) from public, anon;
grant execute on function public.analytics_create_share_link(uuid, text, integer) to authenticated;

create or replace function public.analytics_revoke_share_link(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update analytics_share_links l set revoked_at = now()
   where l.id = p_id and public.analytics_is_admin() and exists (select 1 from analytics_apps a where a.id = l.app_id and a.owner_id = auth.uid());
end $$;
revoke all on function public.analytics_revoke_share_link(uuid) from public, anon;
grant execute on function public.analytics_revoke_share_link(uuid) to authenticated;

-- The page behind a share link. Null for an unknown, revoked or expired token.
create or replace function public.analytics_shared_overview(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare l analytics_share_links%rowtype; a analytics_apps%rowtype; r jsonb;
begin
  if p_token is null or p_token !~ '^shl_[0-9a-f]{32}$' then return null; end if;
  select * into l from analytics_share_links where token_hash = encode(sha256(convert_to(p_token, 'utf8')), 'hex');
  if not found or l.revoked_at is not null or (l.expires_at is not null and l.expires_at < now()) then return null; end if;
  select * into a from analytics_apps where id = l.app_id;
  perform set_config('timezone', a.timezone, true);
  update analytics_share_links set last_viewed_at = now() where id = l.id;
  select jsonb_build_object(
    'app', a.name, 'title', l.name, 'generated_at', now(), 'days', 30,
    'users', (select count(*) from analytics_users where app_id = a.id and environment = 'release'),
    'new_30d', (select count(*) from analytics_users where app_id = a.id and environment = 'release' and first_seen >= now() - interval '30 days'),
    'dau', (select count(distinct user_id) from analytics_events where app_id = a.id and environment = 'release' and created_at >= now() - interval '1 day'),
    'wau', (select count(distinct user_id) from analytics_events where app_id = a.id and environment = 'release' and created_at >= now() - interval '7 days'),
    'mau', (select count(distinct user_id) from analytics_events where app_id = a.id and environment = 'release' and created_at >= now() - interval '30 days'),
    'daily', coalesce((select jsonb_agg(jsonb_build_object('day', d.day, 'active_users', d.active_users, 'new_users', d.new_users) order by d.day)
                       from analytics__daily_live(a.id, 'release', current_date - 29, current_date, null) d), '[]'),
    'revenue_30d', (select coalesce(sum(amount_usd) filter (where kind in ('purchase', 'renewal')), 0) - coalesce(sum(amount_usd) filter (where kind = 'refund'), 0)
                    from analytics_purchases where app_id = a.id and environment = 'release' and created_at >= now() - interval '30 days'),
    'mrr', (select coalesce(sum(analytics_mrr_of(period, amount_usd)) filter (where status = 'active'), 0) from analytics_subscriptions where app_id = a.id and environment = 'release'),
    'active_subscribers', (select count(*) from analytics_subscriptions where app_id = a.id and environment = 'release' and status = 'active' and lower(coalesce(period, '')) <> 'lifetime')
  ) into r;
  return r;
end $$;
revoke all on function public.analytics_shared_overview(text) from public;
grant execute on function public.analytics_shared_overview(text) to anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------------
-- credits: log refused spends (the "out of credits" moment), and read it back
create table if not exists public.analytics_credit_denials (
  id         bigint generated always as identity primary key,
  app_id     uuid not null references public.analytics_apps(id) on delete cascade,
  owner      text not null,
  cost       integer not null,
  balance    integer not null,
  created_at timestamptz not null default now()
);
create index if not exists analytics_credit_denials_app_idx on public.analytics_credit_denials (app_id, created_at desc);
alter table public.analytics_credit_denials enable row level security;
drop policy if exists analytics_credit_denials_owner_read on public.analytics_credit_denials;
create policy analytics_credit_denials_owner_read on public.analytics_credit_denials for select to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_credit_denials.app_id and a.owner_id = auth.uid()));
select cron.schedule('analytics-prune-credit-denials', '40 3 * * *', $cron$delete from public.analytics_credit_denials where created_at < now() - interval '120 days'$cron$);

-- spend, now also recording a refused request (everything else exactly as in 0017)
create or replace function public.analytics_credits_spend(p_app uuid, p_owner text, p_cost integer, p_request text, p_reason text default null)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_req analytics_credit_requests%rowtype;
  v_bal jsonb;
  v_left integer := p_cost;
  v_take integer;
  r record;
begin
  if p_owner is null or p_cost is null or p_cost <= 0 or p_cost > 1000000 then return jsonb_build_object('ok', false, 'error', 'bad_cost'); end if;
  if p_request is null or char_length(p_request) not between 1 and 128 then return jsonb_build_object('ok', false, 'error', 'bad_request_id'); end if;
  if not exists (select 1 from analytics_apps where id = p_app and credits_enabled) then return jsonb_build_object('ok', false, 'error', 'credits_disabled'); end if;
  perform analytics_credits_lock(p_app, p_owner);

  select * into v_req from analytics_credit_requests where app_id = p_app and owner = p_owner and request_id = p_request;
  if found then
    if v_req.cost <> p_cost then return jsonb_build_object('ok', false, 'error', 'request_conflict'); end if;
    return jsonb_build_object('ok', v_req.status = 'spent', 'already', true, 'status', v_req.status, 'balance', analytics_credits_balance(p_app, p_owner));
  end if;

  v_bal := analytics_credits_balance(p_app, p_owner);
  if (v_bal->>'total')::int < p_cost then
    insert into analytics_credit_denials (app_id, owner, cost, balance) values (p_app, p_owner, p_cost, (v_bal->>'total')::int);
    return jsonb_build_object('ok', false, 'error', 'insufficient_credits', 'balance', v_bal, 'shortBy', p_cost - (v_bal->>'total')::int);
  end if;

  for r in
    select g.id, g.remaining
      from analytics_credit_grants g
      left join analytics_subscriptions s
        on s.app_id = g.app_id and s.environment = g.environment and s.original_transaction_id = g.sub_original_txn
     where g.app_id = p_app and g.owner = p_owner and g.remaining > 0
       and (g.kind <> 'subscription' or (s.status in ('active', 'trial') and (s.expires_at is null or s.expires_at > now())))
     order by case g.kind when 'subscription' then 1 when 'pack' then 2 else 3 end, g.created_at, g.id
  loop
    exit when v_left <= 0;
    v_take := least(r.remaining, v_left);
    update analytics_credit_grants set remaining = remaining - v_take where id = r.id;
    insert into analytics_credit_ledger (app_id, owner, delta, kind, grant_id, request_id, note)
    values (p_app, p_owner, -v_take, 'spend', r.id, p_request, left(p_reason, 200));
    v_left := v_left - v_take;
  end loop;

  insert into analytics_credit_requests (app_id, owner, request_id, cost, reason) values (p_app, p_owner, p_request, p_cost, left(p_reason, 200));
  return jsonb_build_object('ok', true, 'spent', p_cost, 'balance', analytics_credits_balance(p_app, p_owner));
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- credit insights
create or replace function public.analytics_credit_insights(p_app uuid, p_days integer default 30)
returns jsonb
language plpgsql stable security invoker set search_path = public
as $$
declare r jsonb;
begin
  perform analytics_use_tz(p_app);
  with bal as (
    select w.owner, (analytics_credits_balance(p_app, w.owner)->>'total')::int as total from analytics_wallets w where w.app_id = p_app
  ), den as (
    select d.owner, min(d.created_at) as first_at from analytics_credit_denials d
    where d.app_id = p_app and d.created_at >= now() - make_interval(days => p_days) group by d.owner
  )
  select jsonb_build_object(
    'wallets',        (select count(*) from bal),
    'empty_wallets',  (select count(*) from bal where total <= 0),
    'avg_balance',    (select coalesce(round(avg(total), 1), 0) from bal),
    'median_balance', (select coalesce(percentile_cont(0.5) within group (order by total), 0) from bal),
    'p90_balance',    (select coalesce(percentile_cont(0.9) within group (order by total), 0) from bal),
    'low_balance_users', (select count(*) from bal where total between 1 and 10),
    'denials',        (select count(*) from analytics_credit_denials d where d.app_id = p_app and d.created_at >= now() - make_interval(days => p_days)),
    'denied_owners',  (select count(*) from den),
    'recovered_owners', (select count(*) from den where exists (
                           select 1 from analytics_credit_ledger l where l.app_id = p_app and l.owner = den.owner and l.kind = 'grant' and l.delta > 0
                             and l.created_at >= den.first_at and l.created_at <= den.first_at + interval '7 days'))
  ) into r;
  return r;
end $$;
revoke all on function public.analytics_credit_insights(uuid, integer) from public, anon;
grant execute on function public.analytics_credit_insights(uuid, integer) to authenticated;
