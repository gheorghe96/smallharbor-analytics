-- 0013: entitlements ignore the environment.
-- A sandbox purchase (TestFlight, App Review, Play license testers) is made in a *release* build, so the app asks for
-- "release" entitlements while the transaction itself says Sandbox/test. Apple's reviewers must see the unlocked app.
-- Real users cannot make sandbox/test purchases, so granting access across environments is safe (RevenueCat does the same).
-- The environment stays on every subscription row, so dashboard analytics still keep debug and release apart.
-- The p_env argument is kept so existing callers are unchanged; it is ignored.
create or replace function public.analytics_entitlements_for(p_app uuid, p_env text, p_user uuid, p_account text default null)
returns jsonb
language sql stable security definer set search_path = public
as $$
  with users as (
    select p_user as user_id
    union
    select user_id from analytics_aliases where app_id = p_app and p_account is not null and account_id = p_account
  ),
  live as (
    select s.* from analytics_subscriptions s join users u on u.user_id = s.user_id
     where s.app_id = p_app and s.status in ('active', 'trial')
       and (s.expires_at is null or s.expires_at > now())
  ),
  granted as (
    select e.key, l.product_id, l.expires_at, l.auto_renew, l.status,
           row_number() over (partition by e.key order by (l.expires_at is null) desc, l.expires_at desc) as rn
      from live l
      join analytics_products p on p.app_id = l.app_id and p.product_id = l.product_id
      join analytics_product_entitlements pe on pe.product_id = p.id
      join analytics_entitlements e on e.id = pe.entitlement_id
  )
  select coalesce(jsonb_object_agg(key, jsonb_build_object(
           'active', true, 'productId', product_id, 'expiresAt', expires_at,
           'willRenew', coalesce(auto_renew, false), 'isTrial', status = 'trial')) filter (where rn = 1), '{}'::jsonb)
    from granted
$$;
