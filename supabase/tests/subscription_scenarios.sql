-- Scenarios for migration 0020 (subscription trend, cohorts, product performance). Rolled back by run-test.sh.
create temp table res (n serial, t text, got text, want text);
create function pg_temp.chk(t text, got anycompatible, want anycompatible) returns void language sql as $f$ insert into res(t, got, want) values (t, got::text, want::text) $f$;
create temp table fx (app uuid, owner uuid);
insert into fx select gen_random_uuid(), (select owner_id from analytics_apps order by created_at limit 1);
insert into analytics_apps (id, owner_id, name) select app, owner, 'sub-test' from fx;
create function pg_temp.app() returns uuid language sql as $f$ select app from fx $f$;
create function pg_temp.u(i int) returns uuid language sql as $f$ select ('00000000-0000-0000-0000-0000000003'||lpad(i::text,2,'0'))::uuid $f$;
create function pg_temp.t(d int, plus interval default interval '8 hours') returns timestamptz language sql as $f$
  select (date_trunc('day', now() at time zone 'UTC') at time zone 'UTC') - make_interval(days => d) + plus $f$;

insert into analytics_users (app_id, user_id, first_seen, platform)
select pg_temp.app(), pg_temp.u(i), pg_temp.t(60), case when i <= 3 or i = 7 then 'ios' else 'android' end from generate_series(1, 7) i;

insert into analytics_subscriptions (app_id, environment, original_transaction_id, user_id, product_id, period, status, auto_renew, started_at, expires_at, expired_at, renewal_count, amount_usd, updated_at)
values
  (pg_temp.app(), 'release', 's1', pg_temp.u(1), 'pro_m', 'month', 'active',  true, pg_temp.t(40), now() + interval '10 days', null, 1, 10, now()),
  (pg_temp.app(), 'release', 's2', pg_temp.u(2), 'pro_m', 'month', 'expired', false, pg_temp.t(40), pg_temp.t(5), pg_temp.t(5), 0, 10, pg_temp.t(5)),
  (pg_temp.app(), 'release', 's3', pg_temp.u(3), 'pro_y', 'year',  'active',  true, pg_temp.t(20), now() + interval '300 days', null, 0, 120, now()),
  (pg_temp.app(), 'release', 's4', pg_temp.u(4), 'pro_m', 'month', 'trial',   true, pg_temp.t(3),  now() + interval '4 days', null, 0, 0, now()),
  (pg_temp.app(), 'release', 's5', pg_temp.u(5), 'pro_w', 'week',  'expired', false, pg_temp.t(10), pg_temp.t(3), pg_temp.t(3), 0, 2, pg_temp.t(3)),
  (pg_temp.app(), 'release', 's6', pg_temp.u(6), 'life',  'lifetime', 'active', false, pg_temp.t(30), null, null, 0, 50, now());

insert into analytics_purchases (app_id, user_id, environment, kind, product_id, amount, amount_usd, currency, created_at)
values
  (pg_temp.app(), pg_temp.u(1), 'release', 'purchase', 'pro_m', 10, 10, 'USD', pg_temp.t(40)),
  (pg_temp.app(), pg_temp.u(1), 'release', 'renewal',  'pro_m', 10, 10, 'USD', pg_temp.t(10)),
  (pg_temp.app(), pg_temp.u(1), 'release', 'refund',   'pro_m', 10, 10, 'USD', pg_temp.t(2)),
  (pg_temp.app(), pg_temp.u(2), 'release', 'purchase', 'pro_m', 10, 10, 'USD', pg_temp.t(40)),
  (pg_temp.app(), pg_temp.u(2), 'release', 'refund',   'pro_m', 10, 10, 'USD', pg_temp.t(39)),
  (pg_temp.app(), pg_temp.u(3), 'release', 'purchase', 'pro_y', 120, 120, 'USD', pg_temp.t(20)),
  (pg_temp.app(), pg_temp.u(4), 'release', 'trial_started', 'pro_m', 0, 0, 'USD', pg_temp.t(3)),
  (pg_temp.app(), pg_temp.u(7), 'release', 'trial_started', 'pro_m', 0, 0, 'USD', pg_temp.t(25)),
  (pg_temp.app(), pg_temp.u(7), 'release', 'purchase', 'pro_m', 10, 10, 'USD', pg_temp.t(24));

-- trend
select pg_temp.chk('1 all subscriptions counted as started', (select sum(new_subs) from analytics_subscription_trend(pg_temp.app(), 45, 'release')), 5::numeric);
select pg_temp.chk('1 two churned (s2, s5)', (select sum(churned_subs) from analytics_subscription_trend(pg_temp.app(), 45, 'release')), 2::numeric);
select pg_temp.chk('1 lifetime is not a subscription', (select count(*) from analytics_subscription_trend(pg_temp.app(), 45, 'release') where active_subs > 5), 0::bigint);
select pg_temp.chk('1 yesterday: s1, s3, s4 live, MRR 20', (select active_subs::text || '/' || mrr_usd::text from analytics_subscription_trend(pg_temp.app(), 7, 'release') where day = current_date - 1), '3/20');
select pg_temp.chk('1 six days ago: s1, s2, s3, s5 live', (select active_subs from analytics_subscription_trend(pg_temp.app(), 10, 'release') where day = current_date - 6), 4::bigint);
select pg_temp.chk('1 churned MRR on the day s2 ended', (select churned_mrr from analytics_subscription_trend(pg_temp.app(), 10, 'release') where day = (pg_temp.t(5))::date), 10::numeric);
select pg_temp.chk('1 new MRR the day s1 and s2 started', (select new_mrr from analytics_subscription_trend(pg_temp.app(), 45, 'release') where day = (pg_temp.t(40))::date), 20::numeric);
select pg_temp.chk('1 weekly plan counted as 4.345 a week', (select churned_mrr from analytics_subscription_trend(pg_temp.app(), 10, 'release') where day = (pg_temp.t(3))::date), 8.69::numeric);
select pg_temp.chk('1 filtered to ios: s1, s2, s3', (select sum(new_subs) from analytics_subscription_trend(pg_temp.app(), 45, 'release', '{"platform":["ios"]}')), 3::numeric);

-- summary + list with filters
select pg_temp.chk('2 summary active', (select active from analytics_subscriptions_summary(pg_temp.app(), 'release')), 2::bigint);
select pg_temp.chk('2 summary trial', (select trial from analytics_subscriptions_summary(pg_temp.app(), 'release')), 1::bigint);
select pg_temp.chk('2 summary MRR', (select mrr_usd from analytics_subscriptions_summary(pg_temp.app(), 'release')), 20::numeric);
select pg_temp.chk('2 summary for ios has no trial', (select trial from analytics_subscriptions_summary(pg_temp.app(), 'release', '{"platform":["ios"]}')), 0::bigint);
select pg_temp.chk('2 list for android', (select count(*) from analytics_subscriptions_list(pg_temp.app(), 'release', null, 100, '{"platform":["android"]}')), 3::bigint);

-- renewal cohorts
select pg_temp.chk('3 monthly subscriptions started in 3 months', (select sum(size) from analytics_renewal_cohorts(pg_temp.app(), 'month', 3, 'release')), 3::numeric);
select pg_temp.chk('3 one reached a first renewal', (select sum(r1) from analytics_renewal_cohorts(pg_temp.app(), 'month', 3, 'release')), 1::numeric);
select pg_temp.chk('3 none reached the second', (select sum(r2) from analytics_renewal_cohorts(pg_temp.app(), 'month', 3, 'release')), 0::numeric);

-- revenue cohorts
select pg_temp.chk('4 three paying users', (select sum(payers) from analytics_revenue_cohorts(pg_temp.app(), 6, 'release')), 4::numeric);
select pg_temp.chk('4 cumulative revenue after 5 months, net of refunds', (select sum(m5 * payers) from analytics_revenue_cohorts(pg_temp.app(), 6, 'release')), 140::numeric);

-- product performance
select pg_temp.chk('5 pro_m sales in 30 days', (select purchases::text || '/' || renewals::text || '/' || refunds::text from analytics_product_performance(pg_temp.app(), 30, 'release') where product_id = 'pro_m'), '1/1/1');
select pg_temp.chk('5 pro_m refund rate', (select refund_rate_pct from analytics_product_performance(pg_temp.app(), 30, 'release') where product_id = 'pro_m'), 50.0::numeric);
select pg_temp.chk('5 pro_m trial to paid', (select trials::text || '/' || trials_converted::text || '/' || trial_to_paid_pct::text from analytics_product_performance(pg_temp.app(), 30, 'release') where product_id = 'pro_m'), '2/1/50.0');
select pg_temp.chk('5 pro_y revenue', (select revenue_usd from analytics_product_performance(pg_temp.app(), 30, 'release') where product_id = 'pro_y'), 120::numeric);
select pg_temp.chk('5 product performance respects filters', (select count(*) from analytics_product_performance(pg_temp.app(), 30, 'release', '{"platform":["android"]}')), 1::bigint);
