-- 0011: count one store transaction once, even when the app and the store notification label it purchase vs renewal.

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

  perform analytics_apply_subscription(p_app, p_user, p_env, p_kind, p_product, p_period,
            coalesce(p_original_txn, p_txn), p_expires, p_auto_renew, v_amt, v_cur, v_usd, p_source, v_at);
  return true;
end $$;
