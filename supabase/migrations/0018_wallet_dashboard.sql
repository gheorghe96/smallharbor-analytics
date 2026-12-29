-- 0018: what the dashboard needs for the wallet: usage statistics, one customer's wallet, and a support adjustment.
-- All three check that the caller is an admin who owns the app.

-- Usage over the last p_days days (UTC days): credits granted, spent (net of refunds), written off; spend by reason;
-- top spenders; what is outstanding now. Security invoker: row level security shows only the caller's own apps.
create or replace function public.analytics_credit_stats(p_app uuid, p_days integer default 30)
returns jsonb
language plpgsql stable security invoker set search_path = public
as $$
declare
  v_since timestamptz := date_trunc('day', now()) - make_interval(days => greatest(least(coalesce(p_days, 30), 365), 1) - 1);
  r jsonb;
begin
  select jsonb_build_object(
    'daily', coalesce((select jsonb_agg(jsonb_build_object('day', d, 'granted', g, 'spent', s, 'lost', l) order by d) from (
        select (created_at at time zone 'utc')::date as d,
               coalesce(sum(delta) filter (where kind = 'grant'), 0) as g,
               -coalesce(sum(delta) filter (where kind in ('spend', 'refund')), 0) as s,
               -coalesce(sum(delta) filter (where kind in ('expire', 'clawback')), 0) as l
          from analytics_credit_ledger where app_id = p_app and created_at >= v_since group by 1) x), '[]'::jsonb),
    'reasons', coalesce((select jsonb_agg(jsonb_build_object('reason', reason, 'spent', spent, 'requests', n) order by spent desc) from (
        select coalesce(nullif(reason, ''), '(none)') as reason, sum(cost) as spent, count(*) as n
          from analytics_credit_requests where app_id = p_app and status = 'spent' and created_at >= v_since group by 1 order by 2 desc limit 20) x), '[]'::jsonb),
    'top', coalesce((select jsonb_agg(jsonb_build_object('owner', owner, 'spent', spent) order by spent desc) from (
        select owner, -sum(delta) as spent from analytics_credit_ledger
         where app_id = p_app and kind in ('spend', 'refund') and created_at >= v_since group by owner having -sum(delta) > 0 order by 2 desc limit 10) x), '[]'::jsonb),
    'outstanding', coalesce((select sum(g.remaining) from analytics_credit_grants g
        left join analytics_subscriptions s on s.app_id = g.app_id and s.environment = g.environment and s.original_transaction_id = g.sub_original_txn
        where g.app_id = p_app and g.remaining > 0
          and (g.kind <> 'subscription' or (s.status in ('active', 'trial') and (s.expires_at is null or s.expires_at > now())))), 0),
    'wallets', (select count(distinct owner) from analytics_credit_grants where app_id = p_app),
    'empty', (select count(*) from (select owner from analytics_credit_grants g
        left join analytics_subscriptions s on s.app_id = g.app_id and s.environment = g.environment and s.original_transaction_id = g.sub_original_txn
        where g.app_id = p_app
        group by owner
        having coalesce(sum(g.remaining) filter (where g.remaining > 0 and (g.kind <> 'subscription'
                 or (s.status in ('active', 'trial') and (s.expires_at is null or s.expires_at > now())))), 0) = 0) e)
  ) into r;
  return r;
end $$;
revoke all on function public.analytics_credit_stats(uuid, integer) from public, anon;
grant execute on function public.analytics_credit_stats(uuid, integer) to authenticated;

-- One customer's wallet: balance, grants and the latest ledger rows.
create or replace function public.analytics_customer_wallet(p_app uuid, p_user uuid)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare v_owner text;
begin
  if not (public.analytics_is_admin() and exists (select 1 from analytics_apps a where a.id = p_app and a.owner_id = auth.uid())) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  v_owner := analytics_credits_owner(p_app, p_user, null);
  return jsonb_build_object(
    'owner', v_owner,
    'balance', analytics_credits_balance(p_app, v_owner),
    'grants', coalesce((select jsonb_agg(to_jsonb(g) order by g.id desc) from (
        select id, kind, amount, remaining, product_id, environment, note, created_at from analytics_credit_grants
         where app_id = p_app and owner = v_owner order by id desc limit 20) g), '[]'::jsonb),
    'ledger', coalesce((select jsonb_agg(to_jsonb(l) order by l.id desc) from (
        select id, delta, kind, request_id, note, created_at from analytics_credit_ledger
         where app_id = p_app and owner = v_owner order by id desc limit 50) l), '[]'::jsonb));
end $$;
revoke all on function public.analytics_customer_wallet(uuid, uuid) from public, anon;
grant execute on function public.analytics_customer_wallet(uuid, uuid) to authenticated;

-- Support: add (positive) or remove (negative) credits for a customer. Removal can only take what they have.
create or replace function public.analytics_credits_adjust(p_app uuid, p_user uuid, p_amount integer, p_note text default null)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare v_owner text;
begin
  if not (public.analytics_is_admin() and exists (select 1 from analytics_apps a where a.id = p_app and a.owner_id = auth.uid())) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  if p_amount is null or p_amount = 0 or abs(p_amount) > 1000000 then return jsonb_build_object('ok', false, 'error', 'bad_amount'); end if;
  v_owner := analytics_credits_owner(p_app, p_user, null);
  if p_amount > 0 then
    return analytics_credits_grant_bonus(p_app, v_owner, p_amount, coalesce(nullif(left(p_note, 190), ''), 'added by support'), null);
  end if;
  return analytics_credits_spend(p_app, v_owner, -p_amount, 'adjust-' || gen_random_uuid()::text, 'removed by support' || coalesce(': ' || nullif(left(p_note, 160), ''), ''));
end $$;
revoke all on function public.analytics_credits_adjust(uuid, uuid, integer, text) from public, anon;
grant execute on function public.analytics_credits_adjust(uuid, uuid, integer, text) to authenticated;
