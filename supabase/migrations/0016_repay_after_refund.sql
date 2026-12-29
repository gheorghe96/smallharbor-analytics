-- 0016: a customer who pays again after a refund gets access back.
-- Until now a refunded subscription stayed 'refunded' for good, so if the store reuses the original transaction id when
-- someone resubscribes (or repurchases) after a refund, they paid and stayed locked out. Both write paths now reactivate
-- on a genuinely NEW payment: a transaction not seen before whose end date is later than the stored one (a one-time
-- purchase: a new transaction). Stale or replayed events cannot undo a refund: replays are de-duplicated by transaction id,
-- and older ones end no later than the stored date.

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
  return true;
end $$;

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
                   when s.status = 'refunded' and not p_refunded
                        and not (not v_lifetime and excluded.expires_at is not null and excluded.expires_at > now()
                                 and excluded.expires_at > coalesce(s.expires_at, '-infinity'::timestamptz))
                        then 'refunded'   -- stays refunded unless a later paid period shows up (a stale transaction cannot undo a refund)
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
