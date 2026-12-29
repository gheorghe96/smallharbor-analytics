-- Dashboard wallet functions (migration 0018), run after 0017 + wallet_scenarios inside a rolled-back transaction.
create temp table res2 (n serial, t text, got text, want text);
create function pg_temp.chk2(t text, got anyelement, want anyelement) returns void language sql as $f$ insert into res2(t, got, want) values (t, got::text, want::text) $f$;

update analytics_apps set credits_enabled = true where id = pg_temp.app();
-- sign in as the owner of the fixture app (and make sure they are an admin inside this transaction)
select set_config('request.jwt.claim.sub', (select owner_id::text from analytics_apps where id = pg_temp.app()), true);
insert into analytics_admins (user_id) select owner_id from analytics_apps where id = pg_temp.app() on conflict do nothing;

select pg_temp.buy(12,'purchase','cr.weekly','week','D1','OD1', interval '7 days');
select pg_temp.spend(12, 30, 'd-r1');
select pg_temp.chk2('wallet: balance 70', (analytics_customer_wallet(pg_temp.app(), pg_temp.u(12))->'balance'->>'total'), '70');
select pg_temp.chk2('wallet: ledger has grant + spend', jsonb_array_length(analytics_customer_wallet(pg_temp.app(), pg_temp.u(12))->'ledger')::text, '2');
select pg_temp.chk2('adjust: add 25', (analytics_credits_adjust(pg_temp.app(), pg_temp.u(12), 25, 'sorry')->'balance'->>'total'), '95');
select pg_temp.chk2('adjust: remove 10', (analytics_credits_adjust(pg_temp.app(), pg_temp.u(12), -10, 'fix')->'balance'->>'total'), '85');
select pg_temp.chk2('adjust: cannot remove more than they have', (analytics_credits_adjust(pg_temp.app(), pg_temp.u(12), -500, null)->>'error'), 'insufficient_credits');
select pg_temp.chk2('adjust: zero rejected', (analytics_credits_adjust(pg_temp.app(), pg_temp.u(12), 0, null)->>'error'), 'bad_amount');
select pg_temp.chk2('stats: spent counts the spend', ((analytics_credit_stats(pg_temp.app(), 7)->'daily'->-1->>'spent')::int >= 30)::text, 'true');
select pg_temp.chk2('stats: reasons include the test spend', (select count(*)::text from jsonb_array_elements(analytics_credit_stats(pg_temp.app(), 7)->'reasons') r where r->>'reason' = 'test') , '1');
select pg_temp.chk2('stats: outstanding is positive', ((analytics_credit_stats(pg_temp.app(), 7)->>'outstanding')::int > 0)::text, 'true');
select pg_temp.chk2('stats: top spenders list', (jsonb_array_length(analytics_credit_stats(pg_temp.app(), 7)->'top') > 0)::text, 'true');

-- not allowed for someone who does not own the app
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000ffff', true);
create function pg_temp.denied(f text) returns text language plpgsql as $f$ begin
  if f = 'wallet' then perform analytics_customer_wallet(pg_temp.app(), pg_temp.u(12)); else perform analytics_credits_adjust(pg_temp.app(), pg_temp.u(12), 5, null); end if;
  return 'allowed'; exception when insufficient_privilege then return 'denied'; end $f$;
select pg_temp.chk2('stranger cannot read a wallet', pg_temp.denied('wallet'), 'denied');
select pg_temp.chk2('stranger cannot adjust a wallet', pg_temp.denied('adjust'), 'denied');
