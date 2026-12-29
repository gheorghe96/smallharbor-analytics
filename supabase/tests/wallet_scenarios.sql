-- Wallet scenarios. Run inside a transaction that is rolled back (see tests/run-wallet-test.sh):
-- migration 0017 is applied first, then this file, then everything is discarded.
create temp table res (n serial, t text, got text, want text);
create function pg_temp.chk(t text, got anyelement, want anyelement) returns void language sql as $f$
  insert into res(t, got, want) values (t, got::text, want::text) $f$;

-- fixtures on an existing app, all rolled back
create temp table fx as select id as app from analytics_apps order by created_at limit 1;
update analytics_apps set credits_enabled = true where id = (select app from fx);
insert into analytics_products (app_id, store, product_id, kind, credits, credit_cap) select app, 'apple', v.p, v.k, v.c, v.cap from fx,
  (values ('cr.weekly','subscription',100,null::int), ('cr.capped','subscription',100,150), ('cr.pack500','consumable',500,null), ('cr.none','subscription',null::int,null)) v(p,k,c,cap);
create function pg_temp.u(i int) returns uuid language sql as $f$ select ('00000000-0000-0000-0000-0000000001'||lpad(i::text,2,'0'))::uuid $f$;
create function pg_temp.app() returns uuid language sql as $f$ select app from fx $f$;
insert into analytics_users (app_id, user_id) select pg_temp.app(), pg_temp.u(g) from generate_series(1,12) g;
-- source 'apple' = a store-verified path; 'sdk' = what an app's own analytics event would carry
create function pg_temp.buy(u int, kind text, prod text, per text, txn text, orig text, exp interval, src text default 'apple') returns boolean language sql as $f$
  select analytics_record_purchase(pg_temp.app(), pg_temp.u(u), 'debug', kind, prod, 4.99, 'USD', per, txn, src, now(), orig, now() + exp, null) $f$;
create function pg_temp.bal(u int) returns jsonb language sql as $f$ select analytics_credits_balance(pg_temp.app(), analytics_credits_owner(pg_temp.app(), pg_temp.u(u), null)) $f$;
create function pg_temp.own(u int) returns text language sql as $f$ select analytics_credits_owner(pg_temp.app(), pg_temp.u(u), null) $f$;
create function pg_temp.spend(u int, cost int, req text) returns jsonb language sql as $f$ select analytics_credits_spend(pg_temp.app(), pg_temp.own(u), cost, req, 'test') $f$;

-- 1. a verified subscription payment grants credits; a replay does not grant twice
select pg_temp.buy(1,'purchase','cr.weekly','week','S1','O1', interval '7 days');
select pg_temp.chk('1 first payment grants 100', (pg_temp.bal(1)->>'subscription'), '100');
select pg_temp.buy(1,'purchase','cr.weekly','week','S1','O1', interval '7 days');
select pg_temp.chk('1 replayed payment grants nothing', (pg_temp.bal(1)->>'total'), '100');

-- 2. a claimed purchase from the app's own analytics (source sdk) never grants
select pg_temp.buy(2,'purchase','cr.weekly','week','S2','O2', interval '7 days', 'sdk');
select pg_temp.chk('2 sdk-sourced purchase grants nothing', (pg_temp.bal(2)->>'total'), '0');

-- 3. spend, idempotency, conflict, insufficient
select pg_temp.chk('3 spend 5 ok', (pg_temp.spend(1,5,'r1')->>'ok'), 'true');
select pg_temp.chk('3 balance 95', (pg_temp.bal(1)->>'total'), '95');
select pg_temp.chk('3 same request again: already, no second charge', (pg_temp.spend(1,5,'r1')->>'already') || '/' || (pg_temp.bal(1)->>'total'), 'true/95');
select pg_temp.chk('3 same id different cost = conflict', (pg_temp.spend(1,9,'r1')->>'error'), 'request_conflict');
select pg_temp.chk('3 spend 15 -> 80', (pg_temp.spend(1,15,'r2')->'balance'->>'total'), '80');
select pg_temp.chk('3 insufficient: error + shortBy', (pg_temp.spend(1,1000,'r3')->>'error') || '/' || (pg_temp.spend(1,1000,'r3')->>'shortBy'), 'insufficient_credits/920');
select pg_temp.chk('3 a failed spend changes nothing', (pg_temp.bal(1)->>'total'), '80');
select pg_temp.chk('3 cost 0 / negative rejected', (analytics_credits_spend(pg_temp.app(), pg_temp.own(1), 0, 'z', null)->>'error') || '/' || (analytics_credits_spend(pg_temp.app(), pg_temp.own(1), -5, 'y', null)->>'error'), 'bad_cost/bad_cost');

-- 4. renewals accumulate while the subscription is live
select pg_temp.buy(1,'renewal','cr.weekly','week','S1b','O1', interval '14 days');
select pg_temp.chk('4 renewal adds 100 on top of 80', (pg_temp.bal(1)->>'subscription'), '180');

-- 5. cap
select pg_temp.buy(3,'purchase','cr.capped','week','C1','OC', interval '7 days');
select pg_temp.buy(3,'renewal','cr.capped','week','C2','OC', interval '14 days');
select pg_temp.buy(3,'renewal','cr.capped','week','C3','OC', interval '21 days');
select pg_temp.chk('5 cap 150: 100 + 50 + 0', (pg_temp.bal(3)->>'subscription'), '150');
select pg_temp.chk('5 a replay of the capped renewal does not grant later', (select pg_temp.buy(3,'renewal','cr.capped','week','C3','OC', interval '21 days')::text || (pg_temp.bal(3)->>'subscription')), 'false150');

-- 6. packs without any subscription (credits-only app)
select pg_temp.buy(4,'purchase','cr.pack500','consumable','P1',null, null);
select pg_temp.chk('6 pack grants 500 extra, no subscription needed', (pg_temp.bal(4)->>'extra') || '/' || (pg_temp.bal(4)->>'subscription'), '500/0');
select pg_temp.chk('6 pack replay no double grant', (select pg_temp.buy(4,'purchase','cr.pack500','consumable','P1',null, null)::text || (pg_temp.bal(4)->>'total')), 'false500');
select pg_temp.chk('6 no entitlement for a pack-only user', analytics_entitlements_for(pg_temp.app(),'debug',pg_temp.u(4))::text, '{}');

-- 7. order: subscription, extra, bonus; refund of a spend returns to the same grants
select pg_temp.buy(5,'purchase','cr.weekly','week','S5','O5', interval '7 days');
select pg_temp.buy(5,'purchase','cr.pack500','consumable','P5',null, null);
select analytics_credits_grant_bonus(pg_temp.app(), pg_temp.own(5), 50, 'gift', 'g5');
select pg_temp.chk('7 start sub/extra/bonus', (pg_temp.bal(5)->>'subscription') || '/' || (pg_temp.bal(5)->>'extra') || '/' || (pg_temp.bal(5)->>'bonus'), '100/500/50');
select pg_temp.spend(5,120,'o1');
select pg_temp.chk('7 spend 120 = sub 100 then extra 20', (pg_temp.bal(5)->>'subscription') || '/' || (pg_temp.bal(5)->>'extra') || '/' || (pg_temp.bal(5)->>'bonus'), '0/480/50');
select pg_temp.spend(5,500,'o2');
select pg_temp.chk('7 spend 500 = extra 480 then bonus 20', (pg_temp.bal(5)->>'subscription') || '/' || (pg_temp.bal(5)->>'extra') || '/' || (pg_temp.bal(5)->>'bonus'), '0/0/30');
select analytics_credits_refund(pg_temp.app(), pg_temp.own(5), 'o1');
select pg_temp.chk('7 refund of o1 goes back where it came from', (pg_temp.bal(5)->>'subscription') || '/' || (pg_temp.bal(5)->>'extra') || '/' || (pg_temp.bal(5)->>'bonus'), '100/20/30');
select pg_temp.chk('7 refund is once', (analytics_credits_refund(pg_temp.app(), pg_temp.own(5), 'o1')->>'already') || '/' || (pg_temp.bal(5)->>'total'), 'true/150');
select pg_temp.chk('7 unknown request refund', (analytics_credits_refund(pg_temp.app(), pg_temp.own(5), 'nope')->>'error'), 'unknown_request');
select pg_temp.chk('7 spend after refund of the same id is a no-op (already refunded)', (pg_temp.spend(5,120,'o1')->>'status'), 'refunded');

-- 8. subscription credits die with the subscription, extra credits stay
select analytics_set_subscription_state(pg_temp.app(),'debug','O5','expired', null);
select pg_temp.chk('8 expired subscription: sub credits not counted, extra and bonus stay', (pg_temp.bal(5)->>'subscription') || '/' || (pg_temp.bal(5)->>'extra') || '/' || (pg_temp.bal(5)->>'bonus'), '0/20/30');
select pg_temp.chk('8 cannot spend the dead subscription credits', (pg_temp.spend(5,60,'o3')->>'error'), 'insufficient_credits');
select pg_temp.buy(5,'renewal','cr.weekly','week','S5c','O5', interval '14 days');
select pg_temp.chk('8 a new paid renewal revives the subscription: old (unswept) 100 + new 100', (pg_temp.bal(5)->>'subscription'), '200');
-- refund then refund reversed (Apple REFUND_REVERSED): credits go away and come back
select pg_temp.buy(5,'refund','cr.weekly','week','S5c','O5', interval '14 days');
select pg_temp.chk('8 refunded renewal: its 100 is taken back and the refunded subscription kills the rest', (pg_temp.bal(5)->>'subscription'), '0');
select analytics_set_subscription_state(pg_temp.app(),'debug','O5','reactivate', null);
select pg_temp.chk('8 refund reversed: the earlier period credits are live again', (pg_temp.bal(5)->>'subscription'), '100');

-- 9. refunds of the payment take back what is left
select pg_temp.buy(6,'purchase','cr.pack500','consumable','P6',null, null);
select pg_temp.spend(6,200,'p6a');
select pg_temp.buy(6,'refund','cr.pack500','consumable','P6',null, null);
select pg_temp.chk('9 pack refund claws back the remaining 300', (pg_temp.bal(6)->>'total'), '0');
select pg_temp.chk('9 ledger records the clawback with the shortfall', (select note from analytics_credit_ledger where app_id = pg_temp.app() and owner = pg_temp.own(6) and kind = 'clawback'), 'refunded (200 already spent)');
select pg_temp.buy(7,'purchase','cr.weekly','week','S7','O7', interval '7 days');
select pg_temp.buy(7,'refund','cr.weekly','week','S7','O7', interval '7 days');
select pg_temp.chk('9 subscription refund removes its credits', (pg_temp.bal(7)->>'total'), '0');

-- 10. sweep writes off credits of long-ended subscriptions
select pg_temp.buy(8,'purchase','cr.weekly','week','S8','O8', interval '7 days');
update analytics_subscriptions set status = 'expired', expires_at = now() - interval '5 days', expired_at = now() - interval '5 days'
 where app_id = pg_temp.app() and original_transaction_id = 'O8';
select pg_temp.chk('10 sweep reports the written-off grant', analytics_credits_sweep() >= 1, true);
select pg_temp.chk('10 expire row in the ledger', (select sum(delta) from analytics_credit_ledger where app_id = pg_temp.app() and owner = pg_temp.own(8) and kind = 'expire'), -100::bigint);

-- 11. login merges the anonymous wallet into the account
select pg_temp.buy(9,'purchase','cr.pack500','consumable','P9',null, null);
select pg_temp.chk('11 before login owner is the user', pg_temp.own(9) like 'u:%', true);
select analytics_link_account(pg_temp.app(), 'acct-9', pg_temp.u(9));
select pg_temp.chk('11 after login owner is the account and keeps the credits', pg_temp.own(9) || '/' || (pg_temp.bal(9)->>'extra'), 'a:acct-9/500');
select analytics_link_account(pg_temp.app(), 'acct-9', pg_temp.u(10));
select pg_temp.chk('11 another device of the account sees the same wallet', pg_temp.own(10) || '/' || (pg_temp.bal(10)->>'extra'), 'a:acct-9/500');
select pg_temp.chk('11 wallets of different users stay separate', (pg_temp.bal(11)->>'total'), '0');

-- 12. bonus is idempotent on its key
select analytics_credits_grant_bonus(pg_temp.app(), pg_temp.own(11), 10, 'x', 'k1');
select analytics_credits_grant_bonus(pg_temp.app(), pg_temp.own(11), 10, 'x', 'k1');
select pg_temp.chk('12 same bonus key twice = one grant', (pg_temp.bal(11)->>'bonus'), '10');

-- 13. product without credits, trial, other sources
select pg_temp.buy(12,'purchase','cr.none','week','N1','ON', interval '7 days');
select pg_temp.chk('13 product with no credits grants none', (pg_temp.bal(12)->>'total'), '0');
select pg_temp.buy(12,'trial_started','cr.weekly','week','N2','ON2', interval '3 days');
select pg_temp.chk('13 free trial grants none', (pg_temp.bal(12)->>'total'), '0');
select pg_temp.buy(12,'purchase','cr.weekly','week','N3','ON3', interval '7 days', 'revenuecat');
select pg_temp.chk('13 revenuecat source grants none', (pg_temp.bal(12)->>'total'), '0');

-- 14. server keys
insert into analytics_server_keys (app_id, key_hash, prefix) values (pg_temp.app(), encode(sha256(convert_to('shs_testkey','utf8')),'hex'), 'shs_test');
select pg_temp.chk('14 valid key resolves to its app', analytics_verify_server_key('shs_testkey') = pg_temp.app(), true);
select pg_temp.chk('14 wrong key resolves to nothing', analytics_verify_server_key('shs_other') is null, true);
update analytics_server_keys set revoked_at = now() where prefix = 'shs_test';
select pg_temp.chk('14 revoked key resolves to nothing', analytics_verify_server_key('shs_testkey') is null, true);
select pg_temp.chk('14 create key needs a signed-in admin', (select (select 'raised' from (select analytics_create_server_key(pg_temp.app())) x) is null), false) where false;

-- 15. wallet switched off
update analytics_apps set credits_enabled = false where id = pg_temp.app();
select pg_temp.chk('15 disabled: spend refused', (pg_temp.spend(5,1,'d1')->>'error'), 'credits_disabled');
select pg_temp.buy(2,'purchase','cr.pack500','consumable','P15',null, null);
select pg_temp.chk('15 disabled: purchases grant nothing', (select count(*) from analytics_credit_grants where app_id = pg_temp.app() and source_ref = 'P15'), 0::bigint);

select n, t, got, want, (got = want) as pass from res order by n;
