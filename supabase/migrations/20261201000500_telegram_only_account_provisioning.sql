DROP POLICY IF EXISTS profiles_insert_self ON public.profiles;
REVOKE INSERT ON public.profiles FROM PUBLIC, anon, authenticated;
REVOKE INSERT (id, full_name, avatar_url) ON public.profiles FROM authenticated;
REVOKE ALL ON FUNCTION public.create_workspace(text, text, text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION private.telegram_auth_alias(p_telegram_user_id bigint)
RETURNS text
LANGUAGE sql
IMMUTABLE
STRICT
SET search_path = pg_catalog
AS $$
  SELECT 'tg-' || p_telegram_user_id::text || '@users.finance-tracker.invalid';
$$;

CREATE OR REPLACE FUNCTION public.lookup_telegram_auth_user(p_telegram_user_id bigint)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, public
SET row_security = off
AS $$
  SELECT ta.user_id
  FROM public.telegram_accounts AS ta
  WHERE ta.telegram_user_id = p_telegram_user_id
    AND ta.status = 'active';
$$;

CREATE OR REPLACE FUNCTION public.provision_telegram_identity(
  p_auth_user_id uuid,
  p_telegram_user_id bigint,
  p_telegram_update_id bigint,
  p_full_name text DEFAULT NULL,
  p_telegram_username text DEFAULT NULL,
  p_first_name text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, private
SET row_security = off
AS $$
DECLARE
  v_email text;
  v_app_metadata jsonb;
  v_existing_user_id uuid;
  v_update_user_id bigint;
  v_update_status text;
  v_full_name text;
BEGIN
  IF p_auth_user_id IS NULL OR p_telegram_user_id IS NULL OR p_telegram_user_id <= 0
     OR p_telegram_update_id IS NULL OR p_telegram_update_id <= 0 THEN
    RAISE EXCEPTION 'Invalid provisioning identity or Telegram update' USING ERRCODE = '22023';
  END IF;

  SELECT u.email, u.raw_app_meta_data
    INTO v_email, v_app_metadata
  FROM auth.users AS u
  WHERE u.id = p_auth_user_id;
  IF NOT FOUND
     OR v_email IS DISTINCT FROM private.telegram_auth_alias(p_telegram_user_id)
     OR coalesce(v_app_metadata ->> 'identity_provider', '') <> 'telegram'
     OR coalesce(v_app_metadata ->> 'telegram_user_id', '') <> p_telegram_user_id::text THEN
    RAISE EXCEPTION 'Auth identity is not a trusted Telegram-provisioned user' USING ERRCODE = '42501';
  END IF;

  SELECT bu.telegram_user_id, bu.processing_status
    INTO v_update_user_id, v_update_status
  FROM public.bot_updates AS bu
  WHERE bu.telegram_update_id = p_telegram_update_id
  FOR UPDATE;
  IF FOUND THEN
    IF v_update_user_id <> p_telegram_user_id OR v_update_status <> 'processed' THEN
      RAISE EXCEPTION 'Telegram update was already used or is inconsistent' USING ERRCODE = '23505';
    END IF;
    SELECT ta.user_id INTO v_existing_user_id
    FROM public.telegram_accounts AS ta
    WHERE ta.telegram_user_id = p_telegram_user_id AND ta.status = 'active';
    IF v_existing_user_id = p_auth_user_id THEN
      RETURN p_auth_user_id;
    END IF;
    RAISE EXCEPTION 'Processed Telegram update has no matching account link' USING ERRCODE = '23505';
  END IF;

  SELECT ta.user_id INTO v_existing_user_id
  FROM public.telegram_accounts AS ta
  WHERE ta.telegram_user_id = p_telegram_user_id
  FOR UPDATE;
  IF FOUND AND v_existing_user_id <> p_auth_user_id THEN
    RAISE EXCEPTION 'Telegram identity is already linked to another account' USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.bot_updates (
    telegram_update_id, telegram_user_id, update_type, processing_status, processed_at
  ) VALUES (
    p_telegram_update_id, p_telegram_user_id, 'account_provision', 'processed', now()
  );

  v_full_name := nullif(left(btrim(coalesce(p_full_name, '')), 120), '');
  INSERT INTO public.profiles (id, full_name)
  VALUES (p_auth_user_id, v_full_name)
  ON CONFLICT (id) DO UPDATE
    SET full_name = coalesce(EXCLUDED.full_name, public.profiles.full_name);

  IF v_existing_user_id IS NULL THEN
    INSERT INTO public.telegram_accounts (
      user_id, telegram_user_id, telegram_username, first_name, status
    ) VALUES (
      p_auth_user_id,
      p_telegram_user_id,
      nullif(left(btrim(coalesce(p_telegram_username, '')), 64), ''),
      nullif(left(btrim(coalesce(p_first_name, '')), 128), ''),
      'active'
    );
  ELSE
    UPDATE public.telegram_accounts
    SET telegram_username = coalesce(nullif(left(btrim(coalesce(p_telegram_username, '')), 64), ''), telegram_username),
        first_name = coalesce(nullif(left(btrim(coalesce(p_first_name, '')), 128), ''), first_name),
        updated_at = now()
    WHERE telegram_user_id = p_telegram_user_id AND user_id = p_auth_user_id;
  END IF;

  INSERT INTO public.activity_logs (
    actor_user_id, action, entity_type, entity_id, source, metadata
  ) VALUES (
    p_auth_user_id, 'telegram.account_provisioned', 'telegram_account', NULL, 'telegram', '{}'::jsonb
  );

  RETURN p_auth_user_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.claim_telegram_recovery_update(
  p_telegram_user_id bigint,
  p_telegram_update_id bigint
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
SET row_security = off
AS $$
BEGIN
  IF p_telegram_user_id IS NULL OR p_telegram_user_id <= 0
     OR p_telegram_update_id IS NULL OR p_telegram_update_id <= 0 THEN
    RAISE EXCEPTION 'Invalid Telegram recovery update' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.telegram_accounts AS ta
    WHERE ta.telegram_user_id = p_telegram_user_id AND ta.status = 'active'
  ) THEN
    RETURN false;
  END IF;

  INSERT INTO public.bot_updates (
    telegram_update_id, telegram_user_id, update_type, processing_status
  ) VALUES (
    p_telegram_update_id, p_telegram_user_id, 'password_recovery', 'processing'
  ) ON CONFLICT (telegram_update_id) DO NOTHING;

  RETURN FOUND;
END;
$$;

CREATE OR REPLACE FUNCTION public.finish_telegram_recovery_update(
  p_telegram_update_id bigint,
  p_succeeded boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
SET row_security = off
AS $$
BEGIN
  UPDATE public.bot_updates
  SET processing_status = CASE WHEN p_succeeded THEN 'processed' ELSE 'failed' END,
      processed_at = CASE WHEN p_succeeded THEN now() ELSE NULL END,
      safe_error_code = CASE WHEN p_succeeded THEN NULL ELSE 'recovery_link_failed' END
  WHERE telegram_update_id = p_telegram_update_id
    AND update_type = 'password_recovery'
    AND processing_status = 'processing';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Recovery update is not claimable' USING ERRCODE = 'P0002';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION private.telegram_auth_alias(bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.lookup_telegram_auth_user(bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.provision_telegram_identity(uuid, bigint, bigint, text, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.claim_telegram_recovery_update(bigint, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.finish_telegram_recovery_update(bigint, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.telegram_auth_alias(bigint) TO service_role;
GRANT EXECUTE ON FUNCTION public.lookup_telegram_auth_user(bigint) TO service_role;
GRANT EXECUTE ON FUNCTION public.provision_telegram_identity(uuid, bigint, bigint, text, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.claim_telegram_recovery_update(bigint, bigint) TO service_role;
GRANT EXECUTE ON FUNCTION public.finish_telegram_recovery_update(bigint, boolean) TO service_role;
