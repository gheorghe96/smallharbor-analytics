-- Scenarios for migration 0019 (filters, rollups, time zone, retention, funnels, conversion). Rolled back by run-test.sh.
create temp table res (n serial, t text, got text, want text);
create function pg_temp.chk(t text, got anycompatible, want anycompatible) returns void language sql as $f$ insert into res(t, got, want) values (t, got::text, want::text) $f$;

create temp table fx (app uuid, owner uuid);
insert into fx select gen_random_uuid(), (select owner_id from analytics_apps order by created_at limit 1);
insert into analytics_apps (id, owner_id, name) select app, owner, 'core-test' from fx;
insert into analytics_admins (user_id) select owner from fx on conflict do nothing;
create function pg_temp.app() returns uuid language sql as $f$ select app from fx $f$;
create function pg_temp.u(i int) returns uuid language sql as $f$ select ('00000000-0000-0000-0000-0000000002'||lpad(i::text,2,'0'))::uuid $f$;
-- UTC midnight d days ago, plus an offset
create function pg_temp.t(d int, plus interval default interval '8 hours') returns timestamptz language sql as $f$
  select (date_trunc('day', now() at time zone 'UTC') at time zone 'UTC') - make_interval(days => d) + plus $f$;

insert into analytics_users (app_id, user_id, first_seen, last_seen, platform, country, app_version, os_version, revenue_usd, props)
select pg_temp.app(), pg_temp.u(i), pg_temp.t(d), pg_temp.t(1), p, c, v, '17.0', rev, pr from (values
  (1, 10, 'ios',     'US', '1.0', 0::numeric, '{}'::jsonb),
  (2, 10, 'ios',     'US', '1.0', 0, '{}'),
  (3, 10, 'android', 'DE', '2.0', 0, '{}'),
  (4,  3, 'ios',     'DE', '2.0', 0, '{}'),
  (5,  3, 'android', 'US', '2.0', 0, '{}'),
  (6,  1, 'ios',     'US', '2.0', 5, '{"plan":"pro"}')) x(i, d, p, c, v, rev, pr);

insert into analytics_events (app_id, user_id, name, screen, created_at)
select pg_temp.app(), pg_temp.u(i), n, s, pg_temp.t(d, interval '8 hours' + m * interval '1 minute') from (values
  (1, 10, 'first_open', null, 0), (1, 10, 'paywall_shown', null, 10), (1, 10, 'paywall_plan_selected', null, 15), (1, 10, 'purchase_started', null, 20), (1, 10, 'purchase', null, 30),
  (1,  9, 'app_open', null, 0), (1, 3, 'app_open', null, 0),
  (2, 10, 'first_open', null, 0), (2, 10, 'paywall_shown', null, 10), (2, 10, 'screen_view', 'Settings', 25),
  (3, 10, 'first_open', null, 0), (3, 10, 'paywall_shown', null, 10), (3, 10, 'paywall_plan_selected', null, 12),
  (4, 3, 'first_open', null, 0), (4, 3, 'paywall_shown', null, 10),
  (5, 3, 'first_open', null, 0),
  (6, 1, 'first_open', null, 0), (6, 1, 'paywall_shown', null, 10), (6, 1, 'purchase_started', null, 12), (6, 1, 'purchase', null, 20)) x(i, d, n, s, m);

-- 1. filters
select pg_temp.chk('1 no keys = everyone', (select count(*) from analytics_filtered_users(pg_temp.app(), 'release', '{}')), 6::bigint);
select pg_temp.chk('1 platform ios', (select count(*) from analytics_filtered_users(pg_temp.app(), 'release', '{"platform":["ios"]}')), 4::bigint);
select pg_temp.chk('1 country DE', (select count(*) from analytics_filtered_users(pg_temp.app(), 'release', '{"country":["DE"]}')), 2::bigint);
select pg_temp.chk('1 ios and US', (select count(*) from analytics_filtered_users(pg_temp.app(), 'release', '{"platform":["ios"],"country":["US"]}')), 3::bigint);
select pg_temp.chk('1 paying', (select count(*) from analytics_filtered_users(pg_temp.app(), 'release', '{"paying":true}')), 1::bigint);
select pg_temp.chk('1 not paying', (select count(*) from analytics_filtered_users(pg_temp.app(), 'release', '{"paying":false}')), 5::bigint);
select pg_temp.chk('1 user property', (select count(*) from analytics_filtered_users(pg_temp.app(), 'release', '{"props":{"plan":"pro"}}')), 1::bigint);
select pg_temp.chk('1 new in last 5 days', (select count(*) from analytics_filtered_users(pg_temp.app(), 'release', '{"new_days":5}')), 3::bigint);
select pg_temp.chk('1 a wrong-shaped key is ignored, not an error', (select count(*) from analytics_filtered_users(pg_temp.app(), 'release', '{"platform":"ios","paying":"yes"}')), 6::bigint);
select pg_temp.chk('1 any of several values', (select count(*) from analytics_filtered_users(pg_temp.app(), 'release', '{"country":["DE","US"],"app_version":["1.0"]}')), 2::bigint);
select pg_temp.chk('1 options list platforms', (analytics_filter_options(pg_temp.app(), 'release')->'platform' @> '["ios","android"]')::text, 'true');
select pg_temp.chk('1 options list property values', (analytics_filter_options(pg_temp.app(), 'release')->'props'->'plan' @> '["pro"]')::text, 'true');

-- 2. rollups agree with the live numbers, filters bypass them
select analytics_rebuild_rollups(pg_temp.app());
select pg_temp.chk('2 rollup rows exist', (select count(*) > 0 from analytics_daily_rollup where app_id = pg_temp.app())::text, 'true');
select pg_temp.chk('2 rollup day equals live day',
  (select (r.active_users, r.new_users, r.events)::text from analytics_daily_rollup r where r.app_id = pg_temp.app() and r.environment = 'release' and r.day = (pg_temp.t(10))::date),
  (select (l.active_users, l.new_users, l.events)::text from analytics__daily_live(pg_temp.app(), 'release', (pg_temp.t(10))::date, (pg_temp.t(10))::date, null) l));
select pg_temp.chk('2 daily_stats total events = real total', (select sum(events) from analytics_daily_stats(pg_temp.app(), 30, 'release')), (select count(*) from analytics_events where app_id = pg_temp.app()));
select pg_temp.chk('2 new users sum', (select sum(new_users) from analytics_daily_stats(pg_temp.app(), 30, 'release')), 6::numeric);
insert into analytics_events (app_id, user_id, name, created_at) values (pg_temp.app(), pg_temp.u(1), 'late', now());
select pg_temp.chk('2 an event after the rollup still shows today', (select sum(events) from analytics_daily_stats(pg_temp.app(), 30, 'release')), (select count(*) from analytics_events where app_id = pg_temp.app()));
select pg_temp.chk('2 filtered daily_stats counts only ios events',
  (select sum(events) from analytics_daily_stats(pg_temp.app(), 30, 'release', '{"platform":["ios"]}')),
  (select count(*) from analytics_events e join analytics_users u using (app_id, user_id) where e.app_id = pg_temp.app() and u.platform = 'ios'));
select analytics_refresh_rollups(8);
select analytics_refresh_rollups(8);
select pg_temp.chk('2 rollup and live agree after refresh', (select sum(events) from analytics_daily_stats(pg_temp.app(), 30, 'release')), (select count(*) from analytics_events where app_id = pg_temp.app()));
select pg_temp.chk('2 summary with filter', (select total_users from analytics_app_summary(pg_temp.app(), 'release', '{"platform":["android"]}')), 2::bigint);
select pg_temp.chk('2 summary without filter', (select total_users from analytics_app_summary(pg_temp.app(), 'release')), 6::bigint);

-- 3. funnels
select pg_temp.chk('3 ordered funnel', (select string_agg(users::text, ',' order by step) from analytics_funnel_ordered(pg_temp.app(), array['first_open','paywall_shown','purchase_started','purchase'], 30, 'release')), '6,5,2,2');
select pg_temp.chk('3 ordered funnel for ios', (select string_agg(users::text, ',' order by step) from analytics_funnel_ordered(pg_temp.app(), array['first_open','paywall_shown','purchase_started','purchase'], 30, 'release', 168, '{"platform":["ios"]}')), '4,4,2,2');
select pg_temp.chk('3 unordered funnel', (select string_agg(users::text, ',' order by step) from analytics_funnel(pg_temp.app(), array['first_open','purchase'], 30, 'release')), '6,2');
select pg_temp.chk('3 breakdown by platform: ios', (select string_agg(users::text, ',' order by step) from analytics_funnel_breakdown(pg_temp.app(), array['first_open','paywall_shown','purchase'], 'platform', 30, 'release') where label = 'ios'), '4,4,2');
select pg_temp.chk('3 breakdown by platform: android', (select string_agg(users::text, ',' order by step) from analytics_funnel_breakdown(pg_temp.app(), array['first_open','paywall_shown','purchase'], 'platform', 30, 'release') where label = 'android'), '2,1,0');
select pg_temp.chk('3 a screen name works as a step', (select users from analytics_funnel_ordered(pg_temp.app(), array['paywall_shown','Settings'], 30, 'release') where step = 2), 1::bigint);
select pg_temp.chk('3 step window: 10 minute window drops late steps', (select users from analytics_funnel_ordered(pg_temp.app(), array['first_open','purchase'], 30, 'release', 0) where step = 2), 0::bigint);

-- 4. retention
select pg_temp.chk('4 cohort of day -10 has 3 users', (select size from analytics_retention(pg_temp.app(), 30, 'release') where cohort_day = (pg_temp.t(10))::date), 3::bigint);
select pg_temp.chk('4 day 1 retention: u1 only', (select r1 from analytics_retention(pg_temp.app(), 30, 'release') where cohort_day = (pg_temp.t(10))::date), 1::bigint);
select pg_temp.chk('4 day 7 exact: u1 (active day -3)', (select r3 from analytics_retention(pg_temp.app(), 30, 'release') where cohort_day = (pg_temp.t(10))::date), 1::bigint);
select pg_temp.chk('4 on-or-after day 1 includes later activity', (select r1 from analytics_retention(pg_temp.app(), 30, 'release', null, null, array[1,3,7,14,30], 3650) where cohort_day = (pg_temp.t(10))::date), 1::bigint);
select pg_temp.chk('4 retention on a chosen event: nobody repeats purchase', (select r1 from analytics_retention(pg_temp.app(), 30, 'release', null, 'purchase') where cohort_day = (pg_temp.t(10))::date), 0::bigint);
select pg_temp.chk('4 filtered cohort: ios only', (select size from analytics_retention(pg_temp.app(), 30, 'release', '{"platform":["ios"]}') where cohort_day = (pg_temp.t(10))::date), 2::bigint);
select pg_temp.chk('4 weekly cohorts return rows', (select count(*) > 0 from analytics_retention(pg_temp.app(), 30, 'release', null, null, array[7,14,28,56,84], 7, 'week'))::text, 'true');
select pg_temp.chk('4 weekly cohort sizes add up', (select sum(size) from analytics_retention(pg_temp.app(), 30, 'release', null, null, array[7,14,28,56,84], 7, 'week')), 6::numeric);

-- 5. stickiness, frequency
select pg_temp.chk('5 stickiness today: MAU counts everyone active this month', (select mau from analytics_stickiness(pg_temp.app(), 7, 'release') order by day desc limit 1), 6::bigint);
select pg_temp.chk('5 frequency adds up to people active in 7 days', (select sum(users) from analytics_frequency(pg_temp.app(), 'release')), 4::numeric);

-- 6. conversion timing and exits
select pg_temp.chk('6 five users reached the paywall', (select users from analytics_conversion_times(pg_temp.app(), 30, 'release') where metric = 'to_paywall'), 5::bigint);
select pg_temp.chk('6 median time to paywall is 10 minutes', (select p50_seconds from analytics_conversion_times(pg_temp.app(), 30, 'release') where metric = 'to_paywall'), 600::numeric);
select pg_temp.chk('6 two bought, median between 20 and 30 min', (select p50_seconds from analytics_conversion_times(pg_temp.app(), 30, 'release') where metric = 'to_purchase'), 1500::numeric);
select pg_temp.chk('6 exits: three left the paywall without buying', (select sum(users) from analytics_paywall_exits(pg_temp.app(), 30, 'release')), 3::numeric);
select pg_temp.chk('6 exits: one opened Settings', (select users from analytics_paywall_exits(pg_temp.app(), 30, 'release') where next_step = 'screen: Settings'), 1::bigint);
select pg_temp.chk('6 exits: one selected a plan then left', (select users from analytics_paywall_exits(pg_temp.app(), 30, 'release') where next_step = 'paywall_plan_selected'), 1::bigint);
select pg_temp.chk('6 exits: one did nothing more', (select users from analytics_paywall_exits(pg_temp.app(), 30, 'release') where next_step = '(no further activity)'), 1::bigint);
select pg_temp.chk('6 paths after first_open: paywall for 5', (select users from analytics_paths(pg_temp.app(), 'first_open', 30, 'release') where next_step = 'paywall_shown'), 5::bigint);
select pg_temp.chk('6 paths after first_open: u5 has nothing', (select users from analytics_paths(pg_temp.app(), 'first_open', 30, 'release') where next_step = '(nothing within 30 min)'), 1::bigint);
select pg_temp.chk('6 releases list both versions', (select count(*) from analytics_version_releases(pg_temp.app(), 'release') where app_version in ('1.0', '2.0')), 2::bigint);

-- 7. time zone: an event at 23:00 UTC belongs to the next day in Auckland
insert into analytics_events (app_id, user_id, name, created_at) values (pg_temp.app(), pg_temp.u(1), 'tz_probe', pg_temp.t(5, interval '23 hours'));
select pg_temp.chk('7 UTC day', (select day from analytics_event_trend(pg_temp.app(), 'tz_probe', 30, 'release') where total = 1), (pg_temp.t(5))::date);
update analytics_apps set timezone = 'Pacific/Auckland' where id = pg_temp.app();
select pg_temp.chk('7 Auckland day is the next one', (select day from analytics_event_trend(pg_temp.app(), 'tz_probe', 30, 'release') where total = 1), (pg_temp.t(5))::date + 1);
select pg_temp.chk('7 rollups were rebuilt for the new zone and still add up', (select sum(events) from analytics_daily_stats(pg_temp.app(), 30, 'release')), (select count(*) from analytics_events where app_id = pg_temp.app()));
create function pg_temp.bad_tz() returns text language plpgsql as $f$ begin update analytics_apps set timezone = 'Mars/Base' where id = pg_temp.app(); return 'accepted'; exception when others then return 'rejected'; end $f$;
select pg_temp.chk('7 unknown zone rejected', pg_temp.bad_tz(), 'rejected');
update analytics_apps set timezone = 'UTC' where id = pg_temp.app();

-- 8. row level security: owner works, a stranger sees and writes nothing
grant all on fx, res to authenticated;
grant usage, select, update on sequence res_n_seq to authenticated;
set local role authenticated;
select set_config('request.jwt.claim.sub', (select owner::text from fx), true);
insert into analytics_segments (app_id, name, filter) values (pg_temp.app(), 'iOS payers', '{"platform":["ios"],"paying":true}');
insert into analytics_annotations (app_id, day, label, kind) values (pg_temp.app(), current_date, 'v2.0 released', 'release');
insert into analytics_event_defs (app_id, name, is_key) values (pg_temp.app(), 'purchase', true);
select pg_temp.chk('8 owner reads own segment', (select count(*) from analytics_segments where app_id = pg_temp.app()), 1::bigint);
select pg_temp.chk('8 owner report works', (select total_users from analytics_app_summary(pg_temp.app(), 'release')), 6::bigint);
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000ffff', true);
select pg_temp.chk('8 stranger sees no segments', (select count(*) from analytics_segments where app_id = pg_temp.app()), 0::bigint);
select pg_temp.chk('8 stranger sees no users in reports', (select total_users from analytics_app_summary(pg_temp.app(), 'release')), 0::bigint);
select pg_temp.chk('8 stranger sees no events in daily stats', (select coalesce(sum(events), 0) from analytics_daily_stats(pg_temp.app(), 30, 'release')), 0::numeric);
create function pg_temp.stranger_insert() returns text language plpgsql as $f$ begin
  insert into analytics_annotations (app_id, day, label) values (pg_temp.app(), current_date, 'x'); return 'allowed';
exception when others then return 'denied'; end $f$;
select pg_temp.chk('8 stranger cannot write annotations', pg_temp.stranger_insert(), 'denied');
reset role;
