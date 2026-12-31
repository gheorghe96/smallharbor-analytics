-- Scenarios for migration 0021 (alerts, health, share links, credit insights). Rolled back by run-test.sh.
create temp table res (n serial, t text, got text, want text);
create function pg_temp.chk(t text, got anycompatible, want anycompatible) returns void language sql as $f$ insert into res(t, got, want) values (t, got::text, want::text) $f$;
create temp table fx (app uuid, owner uuid);
insert into fx select gen_random_uuid(), (select owner_id from analytics_apps order by created_at limit 1);
insert into analytics_apps (id, owner_id, name, credits_enabled) select app, owner, 'ops-test', true from fx;
insert into analytics_admins (user_id) select owner from fx on conflict do nothing;
create function pg_temp.app() returns uuid language sql as $f$ select app from fx $f$;
create function pg_temp.u(i int) returns uuid language sql as $f$ select ('00000000-0000-0000-0000-0000000004'||lpad(i::text,2,'0'))::uuid $f$;
create function pg_temp.t(d int, plus interval default interval '8 hours') returns timestamptz language sql as $f$
  select (date_trunc('day', now() at time zone 'UTC') at time zone 'UTC') - make_interval(days => d) + plus $f$;
grant all on fx, res to authenticated, anon;
grant usage, select, update on sequence res_n_seq to authenticated, anon;

insert into analytics_users (app_id, user_id, first_seen, last_seen, app_version, platform)
select pg_temp.app(), pg_temp.u(i), now() - interval '3 days', now() - interval '1 hour', case when i <= 3 then '1.0' else '2.0' end, 'ios' from generate_series(1, 5) i;

-- health: a silent app
select pg_temp.chk('1 no events: last_event_at is null', (analytics_sdk_health(pg_temp.app(), 'release')->>'last_event_at') is null, true);
select pg_temp.chk('1 24 silent hours', (analytics_sdk_health(pg_temp.app(), 'release')->>'silent_hours')::int, 24);
insert into analytics_events (app_id, user_id, name, created_at) values (pg_temp.app(), pg_temp.u(1), 'x', now() - interval '30 minutes'), (pg_temp.app(), pg_temp.u(2), 'x', now() - interval '5 hours');
select pg_temp.chk('1 events in the last hour', (analytics_sdk_health(pg_temp.app(), 'release')->>'events_1h')::int, 1);
select pg_temp.chk('1 events in 24h', (analytics_sdk_health(pg_temp.app(), 'release')->>'events_24h')::int, 2);
select pg_temp.chk('1 versions listed', jsonb_array_length(analytics_sdk_health(pg_temp.app(), 'release')->'versions'), 2);

-- alerts
insert into analytics_alert_rules (id, app_id, name, metric, threshold, window_days) values
  ('00000000-0000-0000-0000-00000000a001', pg_temp.app(), 'silent', 'no_events', 3, 1),
  ('00000000-0000-0000-0000-00000000a002', pg_temp.app(), 'users down', 'active_users_drop', 30, 1),
  ('00000000-0000-0000-0000-00000000a003', pg_temp.app(), 'refunds', 'refunds_over', 2, 7),
  ('00000000-0000-0000-0000-00000000a004', pg_temp.app(), 'digest', 'digest', 0, 7);
select pg_temp.chk('2 events 30 min ago: not silent', (select breached from analytics_alert_check('00000000-0000-0000-0000-00000000a001')), false);
-- yesterday 4 active users, today 1: a 75% drop
insert into analytics_events (app_id, user_id, name, created_at)
select pg_temp.app(), pg_temp.u(i), 'x', now() - interval '30 hours' from generate_series(1, 4) i;
select pg_temp.chk('2 active users fell more than 30%', (select breached from analytics_alert_check('00000000-0000-0000-0000-00000000a002')), true);
select pg_temp.chk('2 message names the drop', (select message like '%fell%' from analytics_alert_check('00000000-0000-0000-0000-00000000a002')), true);
select pg_temp.chk('2 refunds under limit', (select breached from analytics_alert_check('00000000-0000-0000-0000-00000000a003')), false);
insert into analytics_purchases (app_id, user_id, environment, kind, product_id, amount, amount_usd, currency, created_at)
values (pg_temp.app(), pg_temp.u(1), 'release', 'refund', 'p', 5, 5, 'USD', now()), (pg_temp.app(), pg_temp.u(2), 'release', 'refund', 'p', 5, 5, 'USD', now());
select pg_temp.chk('2 two refunds reach the limit', (select breached from analytics_alert_check('00000000-0000-0000-0000-00000000a003')), true);
select pg_temp.chk('2 digest always has text', (select message like 'ops-test, last 7 days%' from analytics_alert_check('00000000-0000-0000-0000-00000000a004')), true);
-- evaluator fires once, then waits out the cooldown
select pg_temp.chk('3 evaluate fires the breached rules', (select analytics_alerts_evaluate() >= 2), true);
select pg_temp.chk('3 events recorded', (select count(*) from analytics_alert_events where app_id = pg_temp.app() and metric in ('active_users_drop', 'refunds_over')), 2::bigint);
select pg_temp.chk('3 cooldown: a second run adds nothing for them', (select analytics_alerts_evaluate() is not null), true);
select pg_temp.chk('3 still two events', (select count(*) from analytics_alert_events where app_id = pg_temp.app() and metric in ('active_users_drop', 'refunds_over')), 2::bigint);
select pg_temp.chk('3 no webhook = delivery none', (select delivery from analytics_alert_events where app_id = pg_temp.app() and metric = 'refunds_over' limit 1), 'none');
create function pg_temp.bad_hook(u text) returns text language plpgsql as $f$ begin
  insert into analytics_alert_rules (app_id, name, metric, webhook_url) values (pg_temp.app(), 'h', 'digest', u); return 'accepted';
exception when others then return 'rejected'; end $f$;
select pg_temp.chk('4 http webhook rejected', pg_temp.bad_hook('http://example.com/h'), 'rejected');
select pg_temp.chk('4 localhost rejected', pg_temp.bad_hook('https://localhost/h'), 'rejected');
select pg_temp.chk('4 private ip rejected', pg_temp.bad_hook('https://192.168.1.5/h'), 'rejected');
select pg_temp.chk('4 metadata ip rejected', pg_temp.bad_hook('https://169.254.169.254/latest'), 'rejected');
select pg_temp.chk('4 .internal rejected', pg_temp.bad_hook('https://db.internal/h'), 'rejected');
select pg_temp.chk('4 public https accepted', pg_temp.bad_hook('https://hooks.example.com/abc'), 'accepted');

-- share links
create temp table tok (v text);
grant all on tok to authenticated, anon;
set local role authenticated;
select set_config('request.jwt.claim.sub', (select owner::text from fx), true);
insert into tok select analytics_create_share_link(pg_temp.app(), 'Investor', 30);
select pg_temp.chk('5 token has the shl_ prefix', (select v like 'shl_%' from tok), true);
select pg_temp.chk('5 owner sees the link, only the hash is stored', (select count(*) from analytics_share_links where app_id = pg_temp.app() and token_hash <> (select v from tok)), 1::bigint);
reset role;
set local role anon;
select pg_temp.chk('5 anon: valid token returns the app', (select analytics_shared_overview(v)->>'app' from tok), 'ops-test');
select pg_temp.chk('5 anon: no user ids in the payload', (select (analytics_shared_overview(v)::text like '%00000000-0000-0000-0000-0000000004%') from tok), false);
select pg_temp.chk('5 anon: wrong token returns null', analytics_shared_overview('shl_00000000000000000000000000000000') is null, true);
select pg_temp.chk('5 anon: junk returns null', analytics_shared_overview('abc'' or 1=1') is null, true);
reset role;
create function pg_temp.anon_read() returns bigint language plpgsql as $f$ declare n bigint; begin
  set local role anon; select count(*) into n from analytics_share_links; reset role; return n; exception when others then reset role; return -1; end $f$;
select pg_temp.chk('5 anon cannot read the table', pg_temp.anon_read() <= 0, true);
update analytics_share_links set revoked_at = now() where app_id = pg_temp.app();
select pg_temp.chk('5 revoked token returns null', (select analytics_shared_overview(v) is null from tok), true);
update analytics_share_links set revoked_at = null, expires_at = now() - interval '1 minute' where app_id = pg_temp.app();
select pg_temp.chk('5 expired token returns null', (select analytics_shared_overview(v) is null from tok), true);
set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000ffff', true);
create function pg_temp.stranger_link() returns text language plpgsql as $f$ begin perform analytics_create_share_link(pg_temp.app(), 'x', null); return 'allowed'; exception when others then return 'denied'; end $f$;
select pg_temp.chk('5 stranger cannot create links', pg_temp.stranger_link(), 'denied');
create function pg_temp.stranger_check() returns text language plpgsql as $f$ begin perform analytics_alert_check('00000000-0000-0000-0000-00000000a002'); return 'allowed'; exception when others then return 'denied'; end $f$;
select pg_temp.chk('5 stranger cannot run an owner alert check', pg_temp.stranger_check(), 'denied');
reset role;

-- credit insights and denial logging
insert into analytics_products (app_id, store, product_id, kind, credits) values (pg_temp.app(), 'apple', 'ops.pack', 'consumable', 50);
select analytics_record_purchase(pg_temp.app(), pg_temp.u(1), 'release', 'purchase', 'ops.pack', 4.99, 'USD', 'consumable', 'T1', 'apple', now(), null, null, null);
update analytics_credit_ledger set created_at = now() - interval '2 days' where app_id = pg_temp.app();
select pg_temp.chk('6 spend ok', (analytics_credits_spend(pg_temp.app(), analytics_credits_owner(pg_temp.app(), pg_temp.u(1), null), 20, 'q1', 't')->>'ok'), 'true');
select pg_temp.chk('6 spend refused', (analytics_credits_spend(pg_temp.app(), analytics_credits_owner(pg_temp.app(), pg_temp.u(1), null), 500, 'q2', 't')->>'error'), 'insufficient_credits');
select pg_temp.chk('6 refusal logged once', (select count(*) from analytics_credit_denials where app_id = pg_temp.app()), 1::bigint);
select pg_temp.chk('6 successful spend not logged as denial', (select count(*) from analytics_credit_denials where app_id = pg_temp.app() and cost = 20), 0::bigint);
select pg_temp.chk('6 insights: one denied owner', (analytics_credit_insights(pg_temp.app(), 30)->>'denied_owners')::int, 1);
select pg_temp.chk('6 insights: balance 30 median', (analytics_credit_insights(pg_temp.app(), 30)->>'median_balance')::numeric, 30::numeric);
select pg_temp.chk('6 insights: not recovered yet', (analytics_credit_insights(pg_temp.app(), 30)->>'recovered_owners')::int, 0);
select analytics_record_purchase(pg_temp.app(), pg_temp.u(1), 'release', 'purchase', 'ops.pack', 4.99, 'USD', 'consumable', 'T2', 'apple', now(), null, null, null);
select pg_temp.chk('6 insights: pack bought after the refusal counts as recovered', (analytics_credit_insights(pg_temp.app(), 30)->>'recovered_owners')::int, 1);
