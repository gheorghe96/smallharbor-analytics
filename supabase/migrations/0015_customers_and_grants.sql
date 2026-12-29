-- 0015: Customers. Manual grants (give a person an entitlement without a store purchase: support cases, friends,
-- reviewers), entitlements that include them, and the two functions the dashboard's Customers tab uses.

create table public.analytics_grants (
  id              uuid primary key default gen_random_uuid(),
  app_id          uuid not null references public.analytics_apps(id) on delete cascade,
  user_id         uuid not null,
  entitlement_id  uuid not null references public.analytics_entitlements(id) on delete cascade,
  expires_at      timestamptz,                         -- null = until removed
  note            text check (char_length(note) <= 200),
  created_at      timestamptz not null default now()
);
create index analytics_grants_user_idx on public.analytics_grants (app_id, user_id);
alter table public.analytics_grants enable row level security;
create policy analytics_grants_owner_all on public.analytics_grants
  for all to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_grants.app_id and a.owner_id = auth.uid()))
  with check (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_grants.app_id and a.owner_id = auth.uid()));

-- Entitlements now also include live manual grants. When a store subscription and a grant unlock the same entitlement,
-- the one that lasts longest wins (a store subscription wins a tie), so a grant never shortens real access.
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
  cand as (
    select e.key, l.product_id, l.expires_at, l.auto_renew, l.status, false as manual
      from live l
      join analytics_products p on p.app_id = l.app_id and p.product_id = l.product_id
      join analytics_product_entitlements pe on pe.product_id = p.id
      join analytics_entitlements e on e.id = pe.entitlement_id
    union all
    select e.key, 'granted', g.expires_at, false, 'active', true
      from analytics_grants g
      join users u on u.user_id = g.user_id
      join analytics_entitlements e on e.id = g.entitlement_id
     where g.app_id = p_app and (g.expires_at is null or g.expires_at > now())
  ),
  ranked as (
    select c.*, row_number() over (partition by c.key order by (c.expires_at is null) desc, c.expires_at desc, c.manual asc) as rn
      from cand c
  )
  select coalesce(jsonb_object_agg(key,
           jsonb_build_object('active', true, 'productId', product_id, 'expiresAt', expires_at,
                              'willRenew', coalesce(auto_renew, false), 'isTrial', status = 'trial')
           || case when manual then jsonb_build_object('granted', true) else '{}'::jsonb end) filter (where rn = 1), '{}'::jsonb)
    from ranked
$$;

-- What one customer has right now, as the app would see it (all linked accounts included). Dashboard owner only.
create or replace function public.analytics_customer_entitlements(p_app uuid, p_user uuid)
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare r jsonb; acct text;
begin
  if not (public.analytics_is_admin() and exists (select 1 from analytics_apps a where a.id = p_app and a.owner_id = auth.uid())) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  r := analytics_entitlements_for(p_app, 'release', p_user, null);
  for acct in select account_id from analytics_aliases where app_id = p_app and user_id = p_user loop
    r := r || analytics_entitlements_for(p_app, 'release', p_user, acct);
  end loop;
  return r;
end $$;
revoke all on function public.analytics_customer_entitlements(uuid, uuid) from public, anon;
grant execute on function public.analytics_customer_entitlements(uuid, uuid) to authenticated;

-- Customers = anyone with a subscription, purchase, linked account or grant. Search by user id prefix, account id,
-- or a store transaction id (prefix). Row level security applies (security invoker).
create or replace function public.analytics_customers(p_app uuid, p_q text default null, p_limit integer default 50)
returns table (user_id uuid, accounts text, product_id text, status text, expires_at timestamptz, environment text,
               last_seen timestamptz, grants integer, last_activity timestamptz)
language sql stable security invoker set search_path = public
as $$
  with q as (
    select nullif(btrim(p_q), '') as raw,
           replace(replace(replace(nullif(btrim(p_q), ''), '\', '\\'), '%', '\%'), '_', '\_') as t
  ),
  ids as (
    select s.user_id, s.updated_at as at from analytics_subscriptions s where s.app_id = p_app and s.user_id is not null
    union all select p.user_id, p.created_at from analytics_purchases p where p.app_id = p_app and p.user_id is not null
    union all select a.user_id, a.created_at from analytics_aliases a where a.app_id = p_app
    union all select g.user_id, g.created_at from analytics_grants g where g.app_id = p_app
  ),
  cust as (select i.user_id, max(i.at) as last_activity from ids i group by i.user_id),
  latest as (
    select distinct on (s.user_id) s.user_id, s.product_id, s.status, s.expires_at, s.environment
      from analytics_subscriptions s where s.app_id = p_app and s.user_id is not null
     order by s.user_id, (s.status in ('active', 'trial')) desc, s.updated_at desc
  )
  select c.user_id,
         (select string_agg(a.account_id, ', ') from analytics_aliases a where a.app_id = p_app and a.user_id = c.user_id),
         l.product_id, l.status, l.expires_at, l.environment, u.last_seen,
         (select count(*)::int from analytics_grants g where g.app_id = p_app and g.user_id = c.user_id and (g.expires_at is null or g.expires_at > now())),
         c.last_activity
    from cust c
    left join latest l on l.user_id = c.user_id
    left join analytics_users u on u.app_id = p_app and u.user_id = c.user_id
    cross join q
   where q.raw is null
      or c.user_id::text ilike q.t || '%'
      or exists (select 1 from analytics_aliases a where a.app_id = p_app and a.user_id = c.user_id and a.account_id ilike '%' || q.t || '%')
      or exists (select 1 from analytics_subscriptions s where s.app_id = p_app and s.user_id = c.user_id and s.original_transaction_id ilike q.t || '%')
      or exists (select 1 from analytics_purchases p where p.app_id = p_app and p.user_id = c.user_id and p.transaction_id ilike q.t || '%')
   order by c.last_activity desc
   limit least(greatest(p_limit, 1), 200);
$$;
grant execute on function public.analytics_customers(uuid, text, integer) to authenticated;
