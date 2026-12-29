-- 0017: the wallet (credits). Optional per app: nothing changes for apps that do not turn it on.
--
-- Credits come from three places and are spent in this order: subscription credits (granted on every paid period,
-- alive only while that subscription is live), extra credits (consumable packs, never expire), bonus credits
-- (gifts and corrections from the dashboard). A wallet belongs to one owner: the account id after logIn, otherwise
-- the anonymous user id. Every change is a row in the ledger. Grants are keyed by the store transaction id, so a
-- replayed notification or a repeated validate can never grant twice, and only store-verified paths (the sdk validate
-- route and Apple/Google notifications) can grant. Spending is done by the developer's backend with a server key.

alter table public.analytics_apps add column if not exists credits_enabled boolean not null default false;

alter table public.analytics_products drop constraint if exists analytics_products_kind_check;
alter table public.analytics_products add constraint analytics_products_kind_check check (kind in ('subscription', 'lifetime', 'consumable'));
alter table public.analytics_products add column if not exists credits integer check (credits is null or credits >= 0);
alter table public.analytics_products add column if not exists credit_cap integer check (credit_cap is null or credit_cap > 0);

create table public.analytics_wallets (
  app_id uuid not null references public.analytics_apps(id) on delete cascade,
  owner  text not null,
  created_at timestamptz not null default now(),
  primary key (app_id, owner)
);

create table public.analytics_credit_grants (
  id              bigint generated always as identity primary key,
  app_id          uuid not null references public.analytics_apps(id) on delete cascade,
  owner           text not null,
  kind            text not null check (kind in ('subscription', 'pack', 'bonus')),
  amount          integer not null check (amount >= 0),
  remaining       integer not null check (remaining >= 0 and remaining <= amount),
  sub_original_txn text,                      -- subscription credits live while this subscription is live
  environment     text not null default 'release' check (environment in ('debug', 'release')),
  product_id      text,
  source_ref      text,                       -- store transaction id (or a bonus key): grants are idempotent on it
  note            text,
  created_at      timestamptz not null default now()
);
create unique index analytics_credit_grants_source_idx on public.analytics_credit_grants (app_id, source_ref) where source_ref is not null;
create index analytics_credit_grants_owner_idx on public.analytics_credit_grants (app_id, owner) where remaining > 0;

create table public.analytics_credit_requests (
  app_id     uuid not null references public.analytics_apps(id) on delete cascade,
  owner      text not null,
  request_id text not null check (char_length(request_id) between 1 and 128),
  cost       integer not null check (cost > 0),
  status     text not null default 'spent' check (status in ('spent', 'refunded')),
  reason     text,
  created_at timestamptz not null default now(),
  primary key (app_id, owner, request_id)
);

create table public.analytics_credit_ledger (
  id         bigint generated always as identity primary key,
  app_id     uuid not null references public.analytics_apps(id) on delete cascade,
  owner      text not null,
  delta      integer not null,
  kind       text not null check (kind in ('grant', 'spend', 'refund', 'expire', 'clawback', 'adjust')),
  grant_id   bigint,
  request_id text,
  note       text,
  created_at timestamptz not null default now()
);
create index analytics_credit_ledger_owner_idx on public.analytics_credit_ledger (app_id, owner, id desc);
create index analytics_credit_ledger_req_idx on public.analytics_credit_ledger (app_id, owner, request_id) where request_id is not null;

create table public.analytics_server_keys (
  id         bigint generated always as identity primary key,
  app_id     uuid not null references public.analytics_apps(id) on delete cascade,
  key_hash   text not null unique,            -- sha256 of the key; the key itself is shown once and never stored
  prefix     text not null,
  created_at timestamptz not null default now(),
  revoked_at timestamptz
);

alter table public.analytics_wallets         enable row level security;
alter table public.analytics_credit_grants   enable row level security;
alter table public.analytics_credit_requests enable row level security;
alter table public.analytics_credit_ledger   enable row level security;
alter table public.analytics_server_keys     enable row level security;

create policy analytics_wallets_owner_read on public.analytics_wallets for select to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_wallets.app_id and a.owner_id = auth.uid()));
create policy analytics_credit_grants_owner_read on public.analytics_credit_grants for select to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_credit_grants.app_id and a.owner_id = auth.uid()));
create policy analytics_credit_requests_owner_read on public.analytics_credit_requests for select to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_credit_requests.app_id and a.owner_id = auth.uid()));
create policy analytics_credit_ledger_owner_read on public.analytics_credit_ledger for select to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_credit_ledger.app_id and a.owner_id = auth.uid()));
create policy analytics_server_keys_owner_read on public.analytics_server_keys for select to authenticated
  using (public.analytics_is_admin() and exists (select 1 from public.analytics_apps a where a.id = analytics_server_keys.app_id and a.owner_id = auth.uid()));

-- ---------------------------------------------------------------------------
-- Server keys: the secret a developer's backend uses to spend credits. Shown once, stored as a hash.
create or replace function public.analytics_create_server_key(p_app uuid) returns text
language plpgsql security definer set search_path = public
as $$
declare v_key text;
begin
  if auth.uid() is null or not public.analytics_is_admin()
     or not exists (select 1 from analytics_apps where id = p_app and owner_id = auth.uid()) then
    raise exception 'not allowed';
  end if;
  v_key := 'shs_' || replace(gen_random_uuid()::text, '-', '');
  insert into analytics_server_keys (app_id, key_hash, prefix)
  values (p_app, encode(sha256(convert_to(v_key, 'utf8')), 'hex'), left(v_key, 8));
  return v_key;
end $$;
revoke all on function public.analytics_create_server_key(uuid) from public, anon;
grant execute on function public.analytics_create_server_key(uuid) to authenticated;

create or replace function public.analytics_revoke_server_key(p_id bigint) returns void
language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null or not public.analytics_is_admin() then raise exception 'not allowed'; end if;
  update analytics_server_keys k set revoked_at = now()
   where k.id = p_id and k.revoked_at is null
     and exists (select 1 from analytics_apps a where a.id = k.app_id and a.owner_id = auth.uid());
end $$;
revoke all on function public.analytics_revoke_server_key(bigint) from public, anon;
grant execute on function public.analytics_revoke_server_key(bigint) to authenticated;

create or replace function public.analytics_verify_server_key(p_key text) returns uuid
language sql stable security definer set search_path = public
as $$
  select app_id from analytics_server_keys
   where key_hash = encode(sha256(convert_to(coalesce(p_key, ''), 'utf8')), 'hex') and revoked_at is null
$$;
revoke all on function public.analytics_verify_server_key(text) from public, anon, authenticated;
grant execute on function public.analytics_verify_server_key(text) to service_role;

-- ---------------------------------------------------------------------------
-- Who owns the wallet: the account id when known, else the account this user is linked to, else the user itself.
create or replace function public.analytics_credits_owner(p_app uuid, p_user uuid, p_account text default null) returns text
language sql stable security definer set search_path = public
as $$
  select case
    when nullif(p_account, '') is not null then 'a:' || p_account
    when p_user is null then null
    else coalesce((select 'a:' || account_id from analytics_aliases where app_id = p_app and user_id = p_user order by created_at desc limit 1),
                  'u:' || p_user::text)
  end
$$;

-- Live credits of one owner. Subscription credits count only while their subscription is live (active or trial, not past its end).
create or replace function public.analytics_credits_balance(p_app uuid, p_owner text) returns jsonb
language sql stable security definer set search_path = public
as $$
  select jsonb_build_object(
    'subscription', coalesce(sum(g.remaining) filter (where g.kind = 'subscription'), 0)::int,
    'extra',        coalesce(sum(g.remaining) filter (where g.kind = 'pack'), 0)::int,
    'bonus',        coalesce(sum(g.remaining) filter (where g.kind = 'bonus'), 0)::int,
    'total',        coalesce(sum(g.remaining), 0)::int,
    'nextExpiry',   min(s.expires_at) filter (where g.kind = 'subscription'))
    from analytics_credit_grants g
    left join analytics_subscriptions s
      on s.app_id = g.app_id and s.environment = g.environment and s.original_transaction_id = g.sub_original_txn
   where g.app_id = p_app and g.owner = p_owner and g.remaining > 0
     and (g.kind <> 'subscription'
          or (s.status in ('active', 'trial') and (s.expires_at is null or s.expires_at > now())))
$$;

create or replace function public.analytics_credits_lock(p_app uuid, p_owner text) returns void
language plpgsql security definer set search_path = public
as $$
begin
  insert into analytics_wallets (app_id, owner) values (p_app, p_owner) on conflict do nothing;
  perform 1 from analytics_wallets where app_id = p_app and owner = p_owner for update;
end $$;

-- Spend: idempotent on (owner, request id). Order: subscription, extra, bonus (oldest first within each).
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

-- Refund a spend (the generation failed): the credits go back to the grants they came from. Once.
create or replace function public.analytics_credits_refund(p_app uuid, p_owner text, p_request text) returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_req analytics_credit_requests%rowtype;
  r record;
begin
  if p_owner is null or p_request is null then return jsonb_build_object('ok', false, 'error', 'bad_request_id'); end if;
  perform analytics_credits_lock(p_app, p_owner);
  select * into v_req from analytics_credit_requests where app_id = p_app and owner = p_owner and request_id = p_request for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'unknown_request'); end if;
  if v_req.status = 'refunded' then return jsonb_build_object('ok', true, 'already', true, 'balance', analytics_credits_balance(p_app, p_owner)); end if;

  for r in select grant_id, -delta as amt from analytics_credit_ledger
            where app_id = p_app and owner = p_owner and request_id = p_request and kind = 'spend' loop
    update analytics_credit_grants set remaining = least(amount, remaining + r.amt) where id = r.grant_id;
    insert into analytics_credit_ledger (app_id, owner, delta, kind, grant_id, request_id, note) values (p_app, p_owner, r.amt, 'refund', r.grant_id, p_request, 'refund');
  end loop;
  update analytics_credit_requests set status = 'refunded' where app_id = p_app and owner = p_owner and request_id = p_request;
  return jsonb_build_object('ok', true, 'balance', analytics_credits_balance(p_app, p_owner));
end $$;

-- Bonus credits (support gifts, promos). Idempotent when a key is given.
create or replace function public.analytics_credits_grant_bonus(p_app uuid, p_owner text, p_amount integer, p_note text default null, p_key text default null) returns jsonb
language plpgsql security definer set search_path = public
as $$
declare v_id bigint;
begin
  if p_owner is null or p_amount is null or p_amount <= 0 or p_amount > 1000000 then return jsonb_build_object('ok', false, 'error', 'bad_amount'); end if;
  if not exists (select 1 from analytics_apps where id = p_app and credits_enabled) then return jsonb_build_object('ok', false, 'error', 'credits_disabled'); end if;
  perform analytics_credits_lock(p_app, p_owner);
  insert into analytics_credit_grants (app_id, owner, kind, amount, remaining, source_ref, note)
  values (p_app, p_owner, 'bonus', p_amount, p_amount, case when p_key is null then null else 'bonus:' || left(p_key, 120) end, left(p_note, 200))
  on conflict (app_id, source_ref) where source_ref is not null do nothing
  returning id into v_id;
  if v_id is null then return jsonb_build_object('ok', true, 'already', true, 'balance', analytics_credits_balance(p_app, p_owner)); end if;
  insert into analytics_credit_ledger (app_id, owner, delta, kind, grant_id, note) values (p_app, p_owner, p_amount, 'grant', v_id, coalesce(left(p_note, 200), 'bonus'));
  return jsonb_build_object('ok', true, 'balance', analytics_credits_balance(p_app, p_owner));
end $$;

-- Credits for a verified store transaction. Only called from verified paths. Idempotent on the transaction id.
create or replace function public.analytics_credits_grant_purchase(
  p_app uuid, p_user uuid, p_account text, p_env text, p_product text, p_source_ref text, p_sub_txn text default null
) returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_owner text;
  v_prod record;
  v_amount integer;
  v_cur integer;
  v_id bigint;
  v_kind text;
begin
  if p_source_ref is null or p_product is null or p_env not in ('debug', 'release') then return jsonb_build_object('granted', 0, 'reason', 'incomplete'); end if;
  if not exists (select 1 from analytics_apps where id = p_app and credits_enabled) then return jsonb_build_object('granted', 0, 'reason', 'credits_disabled'); end if;
  select kind, credits, credit_cap into v_prod from analytics_products
   where app_id = p_app and product_id = p_product and credits > 0 order by id limit 1;
  if not found then return jsonb_build_object('granted', 0, 'reason', 'no_credits_on_product'); end if;
  v_owner := analytics_credits_owner(p_app, p_user, p_account);
  if v_owner is null then return jsonb_build_object('granted', 0, 'reason', 'no_user'); end if;
  perform analytics_credits_lock(p_app, v_owner);

  if exists (select 1 from analytics_credit_grants where app_id = p_app and source_ref = left(p_source_ref, 128)) then
    return jsonb_build_object('granted', 0, 'duplicate', true);
  end if;

  v_amount := v_prod.credits;
  if v_prod.kind = 'subscription' then
    v_kind := 'subscription';
    if p_sub_txn is null or not exists (select 1 from analytics_subscriptions s
         where s.app_id = p_app and s.environment = p_env and s.original_transaction_id = p_sub_txn
           and s.status in ('active', 'trial') and (s.expires_at is null or s.expires_at > now())) then
      return jsonb_build_object('granted', 0, 'reason', 'subscription_not_active');
    end if;
    if v_prod.credit_cap is not null then
      select coalesce(sum(remaining), 0) into v_cur from analytics_credit_grants
       where app_id = p_app and owner = v_owner and kind = 'subscription' and sub_original_txn = p_sub_txn;
      v_amount := least(v_amount, greatest(v_prod.credit_cap - v_cur, 0));
    end if;
  else
    v_kind := 'pack';
  end if;

  insert into analytics_credit_grants (app_id, owner, kind, amount, remaining, sub_original_txn, environment, product_id, source_ref)
  values (p_app, v_owner, v_kind, v_amount, v_amount, case when v_kind = 'subscription' then p_sub_txn end, p_env, left(p_product, 128), left(p_source_ref, 128))
  returning id into v_id;
  if v_amount > 0 then
    insert into analytics_credit_ledger (app_id, owner, delta, kind, grant_id, note) values (p_app, v_owner, v_amount, 'grant', v_id, left(p_product, 128));
  end if;
  return jsonb_build_object('granted', v_amount, 'owner', v_owner, 'balance', analytics_credits_balance(p_app, v_owner));
end $$;

-- A refunded payment takes back what is left of its credits (what was already spent cannot be recovered).
create or replace function public.analytics_credits_revoke_purchase(p_app uuid, p_source_ref text) returns integer
language plpgsql security definer set search_path = public
as $$
declare r record; v_total integer := 0;
begin
  for r in select id, owner, remaining, amount from analytics_credit_grants where app_id = p_app and source_ref = left(p_source_ref, 128) and kind <> 'bonus' loop
    perform analytics_credits_lock(p_app, r.owner);
    update analytics_credit_grants set remaining = 0 where id = r.id and remaining > 0;
    if r.remaining > 0 then
      insert into analytics_credit_ledger (app_id, owner, delta, kind, grant_id, note)
      values (p_app, r.owner, -r.remaining, 'clawback', r.id, 'refunded' || case when r.amount > r.remaining then ' (' || (r.amount - r.remaining) || ' already spent)' else '' end);
      v_total := v_total + r.remaining;
    end if;
  end loop;
  return v_total;
end $$;

-- Verified store payment seen by record_purchase: grant for a payment, take back for a refund.
-- Only the store's own notifications reach this (source apple / play); analytics events from the app never do.
create or replace function public.analytics_credits_on_payment(
  p_app uuid, p_user uuid, p_env text, p_kind text, p_product text, p_txn text, p_original_txn text, p_source text
) returns void
language plpgsql security definer set search_path = public
as $$
begin
  if p_source not in ('apple', 'play') or p_txn is null then return; end if;
  if p_kind in ('purchase', 'renewal') then
    perform analytics_credits_grant_purchase(p_app, p_user, null, p_env, p_product, p_txn, coalesce(p_original_txn, p_txn));
  elsif p_kind = 'refund' then
    perform analytics_credits_revoke_purchase(p_app, p_txn);
  end if;
end $$;

-- logIn: the anonymous wallet joins the account's wallet.
create or replace function public.analytics_credits_merge(p_app uuid, p_from text, p_to text) returns void
language plpgsql security definer set search_path = public
as $$
begin
  if p_from is null or p_to is null or p_from = p_to then return; end if;
  if not exists (select 1 from analytics_credit_grants where app_id = p_app and owner = p_from)
     and not exists (select 1 from analytics_credit_requests where app_id = p_app and owner = p_from) then return; end if;
  perform analytics_credits_lock(p_app, least(p_from, p_to));
  perform analytics_credits_lock(p_app, greatest(p_from, p_to));
  update analytics_credit_grants set owner = p_to where app_id = p_app and owner = p_from;
  update analytics_credit_ledger set owner = p_to where app_id = p_app and owner = p_from;
  update analytics_credit_requests r set owner = p_to
   where r.app_id = p_app and r.owner = p_from
     and not exists (select 1 from analytics_credit_requests x where x.app_id = p_app and x.owner = p_to and x.request_id = r.request_id);
  delete from analytics_credit_requests where app_id = p_app and owner = p_from;
  delete from analytics_wallets where app_id = p_app and owner = p_from;
end $$;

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
  perform analytics_credits_merge(p_app, 'u:' || p_user::text, 'a:' || p_account);
  return true;
end $$;

-- Daily: subscription credits whose subscription ended more than 3 days ago (the same grace the expiry job uses, so a late
-- renewal notification cannot wipe them) are written off in the ledger.
create or replace function public.analytics_credits_sweep() returns integer
language plpgsql security definer set search_path = public
as $$
declare r record; v_n integer := 0;
begin
  for r in
    select g.id, g.app_id, g.owner, g.remaining
      from analytics_credit_grants g
      left join analytics_subscriptions s
        on s.app_id = g.app_id and s.environment = g.environment and s.original_transaction_id = g.sub_original_txn
     where g.kind = 'subscription' and g.remaining > 0
       and (s.id is null
            or (s.status in ('expired', 'refunded') and coalesce(s.expired_at, s.updated_at) < now() - interval '3 days')
            or (s.status in ('active', 'trial') and s.expires_at is not null and s.expires_at < now() - interval '3 days'))
  loop
    update analytics_credit_grants set remaining = 0 where id = r.id;
    insert into analytics_credit_ledger (app_id, owner, delta, kind, grant_id, note) values (r.app_id, r.owner, -r.remaining, 'expire', r.id, 'subscription ended');
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
select cron.schedule('analytics-credits-sweep', '25 3 * * *', $cron$select public.analytics_credits_sweep()$cron$);

revoke all on function public.analytics_credits_owner(uuid, uuid, text), public.analytics_credits_balance(uuid, text),
  public.analytics_credits_lock(uuid, text), public.analytics_credits_spend(uuid, text, integer, text, text),
  public.analytics_credits_refund(uuid, text, text), public.analytics_credits_grant_bonus(uuid, text, integer, text, text),
  public.analytics_credits_grant_purchase(uuid, uuid, text, text, text, text, text), public.analytics_credits_revoke_purchase(uuid, text),
  public.analytics_credits_on_payment(uuid, uuid, text, text, text, text, text, text), public.analytics_credits_merge(uuid, text, text),
  public.analytics_credits_sweep() from public, anon, authenticated;
grant execute on function public.analytics_credits_owner(uuid, uuid, text), public.analytics_credits_balance(uuid, text),
  public.analytics_credits_lock(uuid, text), public.analytics_credits_spend(uuid, text, integer, text, text),
  public.analytics_credits_refund(uuid, text, text), public.analytics_credits_grant_bonus(uuid, text, integer, text, text),
  public.analytics_credits_grant_purchase(uuid, uuid, text, text, text, text, text), public.analytics_credits_revoke_purchase(uuid, text),
  public.analytics_credits_on_payment(uuid, uuid, text, text, text, text, text, text), public.analytics_credits_merge(uuid, text, text),
  public.analytics_credits_sweep() to service_role;
revoke all on function public.analytics_link_account(uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.analytics_link_account(uuid, text, uuid) to service_role;

-- record_purchase = 0016 + credit hooks (grant on a store-verified payment, take back on a refund)
create or replace function public.analytics_record_purchase(
  p_app uuid, p_user uuid, p_env text, p_kind text, p_product text, p_amount numeric,
  p_currency text, p_period text, p_txn text, p_source text, p_ts timestamptz default now(),
  p_original_txn text default null, p_expires timestamptz default null, p_auto_renew boolean default null
) returns boolean
language plpgsql security definer set search_path = public
as $$
declare
  v_cur text := upper(nullif(left(p_currency, 3), ''));
  v_rate numeric;
  v_usd numeric;
  v_amt numeric := greatest(coalesce(p_amount, 0), 0);
  v_id bigint;
  v_at timestamptz := case when p_ts between now() - interval '30 days' and now() + interval '5 minutes' then p_ts else now() end;
begin
  if p_kind not in ('purchase','renewal','trial_started','refund','cancel') then return false; end if;
  select usd_per_unit into v_rate from analytics_fx where currency = coalesce(v_cur, 'USD');
  v_usd := round(v_amt * coalesce(v_rate, case when v_cur is null then 1 else 0 end), 4);
  if p_kind in ('trial_started','cancel') then v_amt := 0; v_usd := 0; end if;

  -- One store transaction is one payment. The app (StoreKit / Play Billing) and the store's server notifications
  -- can label the same transaction differently (e.g. a resubscribe is 'renewal' to the app but 'purchase' to Apple),
  -- so purchase/renewal are de-duplicated by transaction id across both kinds. The subscription state is still
  -- refreshed (expiry, auto-renew), but no second revenue row is added.
  if p_kind in ('purchase','renewal') and p_txn is not null then
    perform pg_advisory_xact_lock(hashtextextended(p_app::text || ':' || p_env || ':' || left(p_txn, 128), 0));
    if exists (select 1 from analytics_purchases
                where app_id = p_app and environment = p_env and transaction_id = left(p_txn, 128)
                  and kind in ('purchase','renewal')) then
      perform analytics_apply_subscription(p_app, p_user, p_env, p_kind, p_product, p_period,
                coalesce(p_original_txn, p_txn), p_expires, p_auto_renew, v_amt, v_cur, v_usd, p_source, v_at);
      perform analytics_credits_on_payment(p_app, p_user, p_env, p_kind, p_product, p_txn, p_original_txn, p_source);
      return false;
    end if;
  end if;

  insert into analytics_purchases (app_id, user_id, environment, kind, product_id, amount, currency, amount_usd,
                                   period, transaction_id, source, created_at)
  values (p_app, p_user, p_env, p_kind, left(p_product, 128), v_amt, v_cur, v_usd, left(p_period, 32),
          left(p_txn, 128), p_source, v_at)
  on conflict (app_id, environment, kind, transaction_id) where transaction_id is not null do nothing
  returning id into v_id;
  if v_id is null then return false; end if;

  if p_user is not null then
    if p_kind in ('purchase','renewal') then
      update analytics_users set revenue_usd = revenue_usd + v_usd, purchase_count = purchase_count + 1,
             first_purchase_at = coalesce(first_purchase_at, now())
       where app_id = p_app and user_id = p_user;
    elsif p_kind = 'refund' then
      update analytics_users set revenue_usd = greatest(revenue_usd - v_usd, 0)
       where app_id = p_app and user_id = p_user;
    end if;
  end if;

  -- A genuinely new payment (a transaction we have not seen, ending later than what is stored) brings a refunded
  -- subscription back: the customer paid again. Replays of old events never reach here (they are de-duplicated above),
  -- and an older delayed renewal ends no later than the stored date, so a refund cannot be undone by stale data.
  if p_kind in ('purchase','renewal') and coalesce(p_original_txn, p_txn) is not null then
    update analytics_subscriptions
       set status = 'active', expired_at = null, updated_at = now()
     where app_id = p_app and environment = p_env and original_transaction_id = coalesce(p_original_txn, p_txn)
       and status = 'refunded'
       and ((lower(coalesce(p_period, '')) in ('lifetime', 'forever') and p_kind = 'purchase')
            or (p_expires is not null and p_expires > now() and (expires_at is null or p_expires > expires_at)));
  end if;

  perform analytics_apply_subscription(p_app, p_user, p_env, p_kind, p_product, p_period,
            coalesce(p_original_txn, p_txn), p_expires, p_auto_renew, v_amt, v_cur, v_usd, p_source, v_at);
  perform analytics_credits_on_payment(p_app, p_user, p_env, p_kind, p_product, p_txn, p_original_txn, p_source);
  return true;
end $$;
