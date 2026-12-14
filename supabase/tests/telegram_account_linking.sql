BEGIN;

INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES
  ('96000000-0000-0000-0000-000000000001', 'telegram-link-test@example.test', '{}'::jsonb),
  ('96000000-0000-0000-0000-000000000002', 'telegram-link-other@example.test', '{}'::jsonb);

INSERT INTO public.profiles (id, full_name)
VALUES
  ('96000000-0000-0000-0000-000000000001', 'Telegram link test'),
  ('96000000-0000-0000-0000-000000000002', 'Telegram link other test');

INSERT INTO public.telegram_pairing_tokens
  (user_id, token_hash, expires_at, created_at)
VALUES
  ('96000000-0000-0000-0000-000000000001', repeat('a', 64),
    now() + interval '10 minutes', now()),
  ('96000000-0000-0000-0000-000000000001', repeat('b', 64),
    now() + interval '10 minutes', now()),
  ('96000000-0000-0000-0000-000000000002', repeat('c', 64),
    now() + interval '10 minutes', now()),
  ('96000000-0000-0000-0000-000000000001', repeat('d', 64),
    now() + interval '10 minutes', now()),
  ('96000000-0000-0000-0000-000000000002', repeat('e', 64),
    now() - interval '10 minutes', now() - interval '20 minutes');

SET LOCAL ROLE service_role;

DO $$
DECLARE
  v_user_id uuid := '96000000-0000-0000-0000-000000000001';
  v_other_user_id uuid := '96000000-0000-0000-0000-000000000002';
  v_telegram_user_id bigint := 9600000001;
  v_result uuid;
  v_link_count integer;
  v_user_conflict boolean := false;
  v_telegram_conflict boolean := false;
  v_reuse_rejected boolean := false;
  v_expiry_rejected boolean := false;
  v_missing_rejected boolean := false;
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_index
    WHERE indexrelid = 'public.telegram_accounts_one_active_user_idx'::regclass
      AND indisunique
      AND indpred IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Active Telegram account uniqueness index is missing';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_index
    WHERE indexrelid = 'public.telegram_accounts_telegram_user_id_key'::regclass
      AND indisunique
  ) THEN
    RAISE EXCEPTION 'Global Telegram ID uniqueness index is missing';
  END IF;

  v_result := public.consume_telegram_pairing(
    repeat('a', 64), v_telegram_user_id, 'link_test', 'Link', 'Test'
  );
  IF v_result <> v_user_id THEN
    RAISE EXCEPTION 'Initial pairing returned the wrong Supabase user';
  END IF;

  v_result := public.consume_telegram_pairing(
    repeat('d', 64), v_telegram_user_id, 'link_test', 'Link', 'Test'
  );
  IF v_result <> v_user_id THEN
    RAISE EXCEPTION 'An existing same-user Telegram link was not idempotent';
  END IF;

  BEGIN
    PERFORM public.consume_telegram_pairing(
      repeat('b', 64), v_telegram_user_id + 1, 'other_link', 'Other', 'Telegram'
    );
    RAISE EXCEPTION 'A Supabase user was linked to a second active Telegram ID';
  EXCEPTION WHEN unique_violation THEN
    v_user_conflict := true;
  END;
  IF NOT v_user_conflict THEN
    RAISE EXCEPTION 'A second active Telegram link for one Supabase user was accepted';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.telegram_pairing_tokens
    WHERE token_hash = repeat('b', 64) AND consumed_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'A failed pairing attempt consumed its still-valid token';
  END IF;
  v_result := public.consume_telegram_pairing(
    repeat('b', 64), v_telegram_user_id, 'link_retry', 'Link', 'Retry'
  );
  IF v_result <> v_user_id THEN
    RAISE EXCEPTION 'A valid token could not be retried after a failed pairing attempt';
  END IF;

  BEGIN
    PERFORM public.consume_telegram_pairing(
      repeat('c', 64), v_telegram_user_id, 'other_user_link', 'Other', 'User'
    );
    RAISE EXCEPTION 'A Telegram ID was linked to a second Supabase user';
  EXCEPTION WHEN unique_violation THEN
    v_telegram_conflict := true;
  END;
  IF NOT v_telegram_conflict THEN
    RAISE EXCEPTION 'A Telegram ID linked to another Supabase user was accepted';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.telegram_pairing_tokens
    WHERE token_hash = repeat('c', 64) AND consumed_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'A conflicting Telegram identity consumed its pairing token';
  END IF;

  BEGIN
    PERFORM public.consume_telegram_pairing(
      repeat('a', 64), v_telegram_user_id, 'link_test', 'Link', 'Test'
    );
    RAISE EXCEPTION 'A consumed pairing token was reused';
  EXCEPTION WHEN SQLSTATE 'P0002' THEN
    v_reuse_rejected := true;
  END;
  IF NOT v_reuse_rejected THEN
    RAISE EXCEPTION 'A consumed pairing token was accepted';
  END IF;

  BEGIN
    PERFORM public.consume_telegram_pairing(
      repeat('e', 64), v_telegram_user_id + 2, 'expired_link', 'Expired', 'Token'
    );
    RAISE EXCEPTION 'An expired pairing token was accepted';
  EXCEPTION WHEN SQLSTATE 'P0002' THEN
    v_expiry_rejected := true;
  END;
  IF NOT v_expiry_rejected THEN
    RAISE EXCEPTION 'An expired pairing token was accepted';
  END IF;

  BEGIN
    PERFORM public.consume_telegram_pairing(
      repeat('f', 64), v_telegram_user_id + 3, 'missing_link', 'Missing', 'Token'
    );
    RAISE EXCEPTION 'A nonexistent pairing token was accepted';
  EXCEPTION WHEN SQLSTATE 'P0002' THEN
    v_missing_rejected := true;
  END;
  IF NOT v_missing_rejected THEN
    RAISE EXCEPTION 'A nonexistent pairing token was accepted';
  END IF;

  SELECT count(*) INTO v_link_count
  FROM public.telegram_accounts
  WHERE user_id = v_user_id AND status = 'active';
  IF v_link_count <> 1 THEN
    RAISE EXCEPTION 'Expected one active Telegram link for the first Supabase user';
  END IF;

  SELECT count(*) INTO v_link_count
  FROM public.telegram_accounts
  WHERE user_id = v_other_user_id AND status = 'active';
  IF v_link_count <> 0 THEN
    RAISE EXCEPTION 'A conflicting pairing created an active Telegram link';
  END IF;
END;
$$;

RESET ROLE;
ROLLBACK;
