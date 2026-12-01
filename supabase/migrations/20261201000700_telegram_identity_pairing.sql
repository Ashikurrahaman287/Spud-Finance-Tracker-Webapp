ALTER TABLE public.telegram_accounts
  ADD COLUMN IF NOT EXISTS last_name text CHECK (last_name IS NULL OR length(last_name) <= 128),
  ADD COLUMN IF NOT EXISTS last_verified_at timestamptz;

CREATE TABLE public.telegram_pairing_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
  token_hash text NOT NULL UNIQUE CHECK (length(token_hash) = 64),
  expires_at timestamptz NOT NULL CHECK (expires_at > created_at),
  consumed_at timestamptz,
  telegram_user_id bigint CHECK (telegram_user_id IS NULL OR telegram_user_id > 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (consumed_at IS NULL OR consumed_at >= created_at)
);
CREATE INDEX telegram_pairing_tokens_user_created_idx
  ON public.telegram_pairing_tokens (user_id, created_at DESC);

ALTER TABLE public.telegram_pairing_tokens ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.telegram_pairing_tokens FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.issue_telegram_pairing_token(p_token_hash text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_token_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_token_hash IS NULL OR p_token_hash !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Invalid pairing token digest' USING ERRCODE = '22023';
  END IF;
  UPDATE public.telegram_pairing_tokens
  SET consumed_at = coalesce(consumed_at, now())
  WHERE user_id = v_user_id AND consumed_at IS NULL;
  INSERT INTO public.telegram_pairing_tokens (user_id, token_hash, expires_at)
  VALUES (v_user_id, p_token_hash, now() + interval '10 minutes')
  RETURNING id INTO v_token_id;
  INSERT INTO public.activity_logs (actor_user_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, 'telegram.pairing_issued', 'telegram_pairing', v_token_id, 'web');
  RETURN v_token_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.consume_telegram_pairing(
  p_token_hash text,
  p_telegram_user_id bigint,
  p_telegram_username text DEFAULT NULL,
  p_first_name text DEFAULT NULL,
  p_last_name text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public
SET row_security = off
AS $$
DECLARE
  v_token public.telegram_pairing_tokens%ROWTYPE;
BEGIN
  IF p_token_hash IS NULL OR p_token_hash !~ '^[a-f0-9]{64}$'
     OR p_telegram_user_id IS NULL OR p_telegram_user_id <= 0 THEN
    RAISE EXCEPTION 'Invalid pairing request' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_token
  FROM public.telegram_pairing_tokens
  WHERE token_hash = p_token_hash
  FOR UPDATE;
  IF NOT FOUND OR v_token.consumed_at IS NOT NULL OR v_token.expires_at <= now() THEN
    RAISE EXCEPTION 'Pairing token is invalid, expired, or already used' USING ERRCODE = 'P0002';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.telegram_accounts
    WHERE telegram_user_id = p_telegram_user_id
      AND status = 'active' AND user_id <> v_token.user_id
  ) THEN
    RAISE EXCEPTION 'Telegram identity is linked to another account' USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.telegram_accounts (
    user_id, telegram_user_id, telegram_username, first_name, last_name,
    linked_at, status, last_verified_at
  ) VALUES (
    v_token.user_id, p_telegram_user_id,
    nullif(left(btrim(coalesce(p_telegram_username, '')), 64), ''),
    nullif(left(btrim(coalesce(p_first_name, '')), 128), ''),
    nullif(left(btrim(coalesce(p_last_name, '')), 128), ''),
    now(), 'active', now()
  )
  ON CONFLICT (telegram_user_id) DO UPDATE
  SET telegram_username = EXCLUDED.telegram_username,
      first_name = EXCLUDED.first_name,
      last_name = EXCLUDED.last_name,
      last_verified_at = now(),
      updated_at = now()
  WHERE public.telegram_accounts.status = 'active'
    AND public.telegram_accounts.user_id = v_token.user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Telegram identity conflict' USING ERRCODE = '23505';
  END IF;

  UPDATE public.telegram_pairing_tokens
  SET consumed_at = now(), telegram_user_id = p_telegram_user_id
  WHERE id = v_token.id;

  INSERT INTO public.activity_logs (
    actor_user_id, action, entity_type, entity_id, source, metadata
  ) VALUES (
    v_token.user_id, 'telegram.pairing_consumed', 'telegram_account', v_token.user_id,
    'telegram', jsonb_build_object('telegram_user_id', p_telegram_user_id)
  );

  RETURN v_token.user_id;
END;
$$;

REVOKE ALL ON FUNCTION public.issue_telegram_pairing_token(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.consume_telegram_pairing(text, bigint, text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.issue_telegram_pairing_token(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.consume_telegram_pairing(text, bigint, text, text, text) TO service_role;
