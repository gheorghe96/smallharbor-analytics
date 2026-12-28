-- 0012: Smallharbor Purchases. Products, entitlements, offerings and account aliases, plus the functions the
-- `sdk` edge function uses to bind a validated store transaction to a user and to answer "is this user pro?".
-- Additive only: nothing existing is changed except one new nullable column on analytics_apps.
-- Touches analytics_* objects only.

alter table public.analytics_apps add column if not exists package_name text;   -- Android package, checked on every Play receipt

-- ---------------------------------------------------------------------------
-- Catalog (edited from the dashboard by the app owner)
-- ---------------------------------------------------------------------------
create table public.analytics_products (
  id          uuid primary key default gen_random_uuid(),
  app_id      uuid not null references public.analytics_apps(id) on delete cascade,
  store       text not null check (store in ('apple', 'google')),
  product_id  text not null check (char_length(product_id) between 1 and 128),
  kind        text not null default 'subscription' check (kind in ('subscription', 'lifetime')),
  created_at  timestamptz not null default now(),
  unique (app_id, store, product_id)
);

create table public.analytics_entitlements (
  id          uuid primary key default gen_random_uuid(),
  app_id      uuid not null references public.analytics_apps(id) on delete cascade,
  key         text not null check (key ~ '^[a-z0-9_]{1,40}$'),
  name        text,
  created_at  timestamptz not null default now(),
  unique (app_id, key)
);

create table public.analytics_product_entitlements (
  product_id      uuid not null references public.analytics_products(id) on delete cascade,
  entitlement_id  uuid not null references public.analytics_entitlements(id) on delete cascade,
  primary key (product_id, entitlement_id)
);

create table public.analytics_offerings (
  id          uuid primary key default gen_random_uuid(),
  app_id      uuid not null references public.analytics_apps(id) on delete cascade,
  key         text not null check (key ~ '^[a-z0-9_]{1,40}$'),
  is_current  boolean not null default false,
  created_at  timestamptz not null default now(),
  unique (app_id, key)
);
create unique index analytics_offerings_one_current on public.analytics_offerings (app_id) where is_current;

create table public.analytics_packages (
  id                 uuid primary key default gen_random_uuid(),
  offering_id        uuid not null references public.analytics_offerings(id) on delete cascade,
  kind               text not null check (kind in ('weekly', 'monthly', 'two_month', 'three_month', 'six_month', 'annual', 'lifetime', 'custom')),
  position           integer not null default 0,
  apple_product_id   text,
  google_product_id  text,
  check (apple_product_id is not null or google_product_id is not null)
);
create index analytics_packages_offering_idx on public.analytics_packages (offering_id, position);

-- logIn(accountId): ties a device's anonymous user to the developer's own account id, so purchases follow the
-- account across devices and reinstalls. Written only by the edge function.
create table public.analytics_aliases (
  app_id      uuid not null references public.analytics_apps(id) on delete cascade,
  account_id  text not null check (char_length(account_id) between 1 and 128),
  user_id     uuid not null,
  created_at  timestamptz not null default now(),
  primary key (app_id, account_id, user_id)
);
create index analytics_aliases_user_idx on public.analytics_aliases (app_id, user_id);

alter table public.analytics_products             enable row level security;
alter table public.analytics_entitlements         enable row level security;
alter table public.analytics_product_entitlements enable row level security;
alter table public.analytics_offerings            enable row level security;
alter table public.analytics_packages             enable row level security;
alter table public.analytics_aliases              enable row level security;

create policy analytics_products_owner_all on public.analytics_products
  for all to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_products.app_id and a.owner_id = auth.uid()))
  with check (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_products.app_id and a.owner_id = auth.uid()));

create policy analytics_entitlements_owner_all on public.analytics_entitlements
  for all to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_entitlements.app_id and a.owner_id = auth.uid()))
  with check (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_entitlements.app_id and a.owner_id = auth.uid()));

create policy analytics_product_entitlements_owner_all on public.analytics_product_entitlements
  for all to authenticated
  using (public.analytics_is_admin() and exists (
    select 1 from public.analytics_products p join public.analytics_apps a on a.id = p.app_id
     where p.id = analytics_product_entitlements.product_id and a.owner_id = auth.uid()))
  with check (public.analytics_is_admin() and exists (
    select 1 from public.analytics_products p join public.analytics_apps a on a.id = p.app_id
     where p.id = analytics_product_entitlements.product_id and a.owner_id = auth.uid())
    and exists (
    select 1 from public.analytics_entitlements e join public.analytics_apps a on a.id = e.app_id
     where e.id = analytics_product_entitlements.entitlement_id and a.owner_id = auth.uid()));

create policy analytics_offerings_owner_all on public.analytics_offerings
  for all to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_offerings.app_id and a.owner_id = auth.uid()))
  with check (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_offerings.app_id and a.owner_id = auth.uid()));

create policy analytics_packages_owner_all on public.analytics_packages
  for all to authenticated
  using (public.analytics_is_admin() and exists (
    select 1 from public.analytics_offerings o join public.analytics_apps a on a.id = o.app_id
     where o.id = analytics_packages.offering_id and a.owner_id = auth.uid()))
  with check (public.analytics_is_admin() and exists (
    select 1 from public.analytics_offerings o join public.analytics_apps a on a.id = o.app_id
     where o.id = analytics_packages.offering_id and a.owner_id = auth.uid()));

create policy analytics_aliases_owner_read on public.analytics_aliases
  for select to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_aliases.app_id and a.owner_id = auth.uid()));

-- ---------------------------------------------------------------------------
-- Bind a store transaction (already verified by the edge function) to a user. No revenue is recorded here:
-- money events come from the SDK tracking and the store notifications, exactly as before.
-- Re-binding is allowed on purpose: restoring on another account moves the subscription to the newest caller.
-- ---------------------------------------------------------------------------
create or replace function public.analytics_bind_subscription(
  p_app uuid, p_user uuid, p_env text, p_original_txn text, p_product text, p_period text,
  p_started timestamptz, p_expires timestamptz, p_auto_renew boolean, p_trial boolean, p_refunded boolean
) returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_lifetime boolean := lower(coalesce(p_period, '')) in ('lifetime', 'forever');
  v_status text;
begin
  if p_original_txn is null or p_user is null or p_env not in ('debug', 'release') then return; end if;
  v_status := case
    when p_refunded then 'refunded'
    when not v_lifetime and p_expires is not null and p_expires <= now() then 'expired'
    when p_trial then 'trial'
    else 'active' end;

  insert into analytics_subscriptions as s (app_id, environment, original_transaction_id, user_id, product_id, period,
      status, auto_renew, started_at, expires_at, expired_at, source, updated_at)
  values (p_app, p_env, p_original_txn, p_user, left(p_product, 128), left(p_period, 32), v_status,
      case when v_lifetime then false else p_auto_renew end, coalesce(p_started, now()),
      case when v_lifetime then null else p_expires end,
      case when v_status in ('expired', 'refunded') then now() end, 'sdk', now())
  on conflict (app_id, environment, original_transaction_id) do update set
    user_id    = excluded.user_id,
    product_id = coalesce(excluded.product_id, s.product_id),
    period     = coalesce(excluded.period, s.period),
    status     = case
                   when s.status = 'refunded' and not p_refunded then 'refunded'   -- only a store notification un-refunds
                   when v_lifetime and not p_refunded then 'active'
                   when p_refunded then 'refunded'
                   -- never shorten: a stale transaction must not expire a subscription that renewed since
                   when greatest(s.expires_at, excluded.expires_at) is not null
                        and greatest(s.expires_at, excluded.expires_at) <= now() then 'expired'
                   when s.status = 'trial' and p_trial then 'trial'
                   else 'active' end,
    expires_at = case when v_lifetime then null else greatest(s.expires_at, excluded.expires_at) end,
    auto_renew = coalesce(excluded.auto_renew, s.auto_renew),
    expired_at = case when p_refunded or (not v_lifetime and greatest(s.expires_at, excluded.expires_at) <= now())
                      then coalesce(s.expired_at, now()) else null end,
    updated_at = now();
end $$;
revoke all on function public.analytics_bind_subscription(uuid, uuid, text, text, text, text, timestamptz, timestamptz, boolean, boolean, boolean) from public, anon, authenticated;
grant execute on function public.analytics_bind_subscription(uuid, uuid, text, text, text, text, timestamptz, timestamptz, boolean, boolean, boolean) to service_role;

-- logIn: remember that this device user belongs to the account. At most 20 devices per account.
create or replace function public.analytics_link_account(p_app uuid, p_account text, p_user uuid)
returns boolean
language plpgsql security definer set search_path = public
as $$
begin
  if p_account is null or p_user is null or char_length(p_account) not between 1 and 128 then return false; end if;
  if (select count(*) from analytics_aliases where app_id = p_app and account_id = p_account) >= 20
     and not exists (select 1 from analytics_aliases where app_id = p_app and account_id = p_account and user_id = p_user) then
    return false;
  end if;
  insert into analytics_aliases (app_id, account_id, user_id) values (p_app, p_account, p_user) on conflict do nothing;
  return true;
end $$;
revoke all on function public.analytics_link_account(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.analytics_link_account(uuid, text, uuid) to service_role;

-- "Is this user pro?": the active entitlements of a user (and of every device linked to the same account), as
-- { "<key>": { active, productId, expiresAt, willRenew, isTrial } }. Environments never mix.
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
     where s.app_id = p_app and s.environment = p_env and s.status in ('active', 'trial')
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
revoke all on function public.analytics_entitlements_for(uuid, text, uuid, text) from public, anon, authenticated;
grant execute on function public.analytics_entitlements_for(uuid, text, uuid, text) to service_role;
