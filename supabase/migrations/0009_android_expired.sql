-- 0009: Android 'subscription_expired' ends the subscription even though its end date is only an estimate.
-- (Play gives the app no real end date; the app sends one it estimated, which the date window below can never match.)

create or replace function public.analytics_ingest_batch(
  p_app_id uuid, p_user jsonb, p_events jsonb, p_country text, p_environment text default 'release'
) returns integer
language plpgsql security definer set search_path = public
as $$
declare
  v_user uuid := (p_user->>'id')::uuid;
  v_env text := case when p_environment = 'debug' then 'debug' else 'release' end;
  v_count integer := 0;
  v_sessions integer;
  e jsonb;
  v_ts timestamptz;
  v_props jsonb;
  v_name text;
begin
  select count(*) into v_sessions
  from jsonb_array_elements(p_events) x where x->>'name' = 'session_start';

  insert into public.analytics_users as u (app_id, user_id, platform, os_version, app_version,
                                 device_model, locale, country, session_count, props, environment, external_id)
  values (p_app_id, v_user, p_user->>'platform', p_user->>'osVersion', p_user->>'appVersion',
          p_user->>'deviceModel', p_user->>'locale', p_country, v_sessions,
          coalesce(p_user->'props', '{}'::jsonb), v_env, left(nullif(p_user->>'externalId', ''), 128))
  on conflict (app_id, user_id) do update set
    last_seen     = now(),
    environment   = excluded.environment,
    platform      = coalesce(excluded.platform, u.platform),
    os_version    = coalesce(excluded.os_version, u.os_version),
    app_version   = coalesce(excluded.app_version, u.app_version),
    device_model  = coalesce(excluded.device_model, u.device_model),
    locale        = coalesce(excluded.locale, u.locale),
    country       = coalesce(excluded.country, u.country),
    session_count = u.session_count + v_sessions,
    props         = u.props || excluded.props,
    external_id   = coalesce(excluded.external_id, u.external_id);

  for e in select * from jsonb_array_elements(p_events) loop
    v_name := left(e->>'name', 64);
    continue when coalesce(v_name, '') = '';
    v_props := case when jsonb_typeof(e->'props') = 'object' then e->'props' else '{}'::jsonb end;
    v_ts := case when (e->>'ts')::timestamptz between now() - interval '7 days' and now() + interval '5 minutes'
                 then (e->>'ts')::timestamptz else now() end;

    -- The app saw StoreKit report this subscription as expired: mark it right away instead of waiting for the daily job.
    -- Ignored if a later renewal is already known (the reported end date must not be older than the stored one).
    if v_name = 'subscription_expired' then
      update analytics_subscriptions s
         set status = 'expired', expired_at = now(), updated_at = now()
       where s.app_id = p_app_id and s.environment = v_env
         and s.original_transaction_id = left(nullif(v_props->>'originalTransactionId', ''), 128)
         and s.status in ('active', 'trial')
         and s.expires_at is not null
         and (
           -- Android: the app only reports this once Google Play stopped listing the purchase, so it has ended.
           exists (select 1 from analytics_users u where u.app_id = p_app_id and u.user_id = v_user and u.platform = 'android')
           or case when (v_props->>'expiresAt') ~ '^\d{4}-\d{2}-\d{2}' then (v_props->>'expiresAt')::timestamptz end
              between s.expires_at and now()
         );
    end if;

    -- Existing subscriber seen by the SDK (no revenue, no purchase row): create/refresh the subscription only.
    if v_name = 'subscription_sync' then
      perform analytics_apply_subscription(
        p_app_id, v_user, v_env, 'purchase', v_props->>'productId', v_props->>'period',
        left(nullif(v_props->>'originalTransactionId', ''), 128),
        case when (v_props->>'expiresAt') ~ '^\d{4}-\d{2}-\d{2}' then (v_props->>'expiresAt')::timestamptz end,
        case when v_props->>'autoRenew' in ('true','false') then (v_props->>'autoRenew')::boolean end,
        case when (v_props->>'amount') ~ '^[0-9]+(\.[0-9]+)?$' then (v_props->>'amount')::numeric else 0 end,
        v_props->>'currency',
        round(case when (v_props->>'amount') ~ '^[0-9]+(\.[0-9]+)?$' then (v_props->>'amount')::numeric else 0 end
              * coalesce((select usd_per_unit from analytics_fx where currency = upper(left(v_props->>'currency', 3))), 0), 4),
        'sdk',
        case when (v_props->>'startedAt') ~ '^\d{4}-\d{2}-\d{2}' then (v_props->>'startedAt')::timestamptz else now() end);
    end if;

    if v_name in ('purchase','renewal','trial_started','refund','cancel') then
      if not analytics_record_purchase(
           p_app_id, v_user, v_env, v_name,
           v_props->>'productId',
           case when (v_props->>'amount') ~ '^[0-9]+(\.[0-9]+)?$' then (v_props->>'amount')::numeric else 0 end,
           v_props->>'currency', v_props->>'period', v_props->>'transactionId', 'sdk', v_ts,
           left(nullif(v_props->>'originalTransactionId', ''), 128),
           case when (v_props->>'expiresAt') ~ '^\d{4}-\d{2}-\d{2}' then (v_props->>'expiresAt')::timestamptz end,
           case when v_props->>'autoRenew' in ('true','false') then (v_props->>'autoRenew')::boolean end) then
        continue; -- duplicate transaction: skip the event too
      end if;
    end if;

    insert into public.analytics_events (app_id, user_id, name, screen, session_id, props, created_at, environment)
    values (p_app_id, v_user, v_name, left(e->>'screen', 128), left(e->>'sessionId', 64), v_props, v_ts, v_env);
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;
