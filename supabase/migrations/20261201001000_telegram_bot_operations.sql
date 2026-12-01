CREATE TABLE public.bot_request_nonces (
  nonce uuid PRIMARY KEY,
  expires_at timestamptz NOT NULL
);

ALTER TABLE public.bot_request_nonces ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.bot_request_nonces FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.consume_bot_request_nonce(
  p_nonce uuid,
  p_timestamp timestamptz
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
SET row_security = off
AS $$
DECLARE
  v_inserted uuid;
BEGIN
  IF p_nonce IS NULL OR p_timestamp IS NULL
     OR p_timestamp < now() - interval '5 minutes'
     OR p_timestamp > now() + interval '30 seconds' THEN
    RETURN false;
  END IF;

  DELETE FROM public.bot_request_nonces WHERE expires_at < now();
  INSERT INTO public.bot_request_nonces (nonce, expires_at)
  VALUES (p_nonce, now() + interval '6 minutes')
  ON CONFLICT DO NOTHING
  RETURNING nonce INTO v_inserted;

  RETURN v_inserted IS NOT NULL;
END;
$$;

CREATE OR REPLACE FUNCTION private.resolve_telegram_workspace(
  p_telegram_user_id bigint,
  p_require_write boolean
)
RETURNS TABLE (
  user_id uuid,
  workspace_id uuid,
  preferred_currency text,
  workspace_timezone text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid;
  v_workspace_count integer;
BEGIN
  IF p_telegram_user_id IS NULL OR p_telegram_user_id <= 0 THEN
    RAISE EXCEPTION 'Telegram account is not linked' USING ERRCODE = '42501';
  END IF;

  SELECT ta.user_id INTO v_user_id
  FROM public.telegram_accounts AS ta
  JOIN public.profiles AS p ON p.id = ta.user_id AND p.status = 'active'
  WHERE ta.telegram_user_id = p_telegram_user_id AND ta.status = 'active';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Telegram account is not linked' USING ERRCODE = '42501';
  END IF;

  SELECT count(*) INTO v_workspace_count
  FROM public.workspace_members AS wm
  JOIN public.workspaces AS w ON w.id = wm.workspace_id AND w.archived_at IS NULL
  WHERE wm.user_id = v_user_id AND wm.status = 'active'
    AND (NOT p_require_write OR wm.role IN ('owner', 'editor'));

  IF v_workspace_count <> 1 THEN
    RAISE EXCEPTION 'A single active workspace is required' USING ERRCODE = 'P0002';
  END IF;

  RETURN QUERY
  SELECT v_user_id, w.id, us.preferred_currency, w.timezone
  FROM public.workspace_members AS wm
  JOIN public.workspaces AS w ON w.id = wm.workspace_id AND w.archived_at IS NULL
  LEFT JOIN public.user_settings AS us ON us.user_id = v_user_id
  WHERE wm.user_id = v_user_id AND wm.status = 'active'
    AND (NOT p_require_write OR wm.role IN ('owner', 'editor'));
END;
$$;

CREATE OR REPLACE FUNCTION public.bot_post_income_expense(
  p_telegram_user_id bigint,
  p_transaction_type text,
  p_amount numeric,
  p_description text,
  p_idempotency_key text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
DECLARE
  v_context record;
  v_account_id uuid;
  v_account_count integer;
  v_minor_units integer;
  v_amount_minor bigint;
  v_transaction_id uuid;
  v_description text := btrim(coalesce(p_description, ''));
BEGIN
  IF p_transaction_type IS NULL OR p_transaction_type NOT IN ('income', 'expense')
     OR p_amount IS NULL OR p_amount <= 0
     OR p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 1 AND 200
     OR length(v_description) NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Invalid transaction details' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, true);
  IF v_context.preferred_currency IS NULL THEN
    RAISE EXCEPTION 'Set a preferred currency in web settings first' USING ERRCODE = 'P0002';
  END IF;

  v_minor_units := CASE
    WHEN v_context.preferred_currency IN (
      'BIF', 'CLP', 'DJF', 'GNF', 'ISK', 'JPY', 'KMF', 'KRW',
      'PYG', 'RWF', 'UGX', 'UYI', 'VND', 'VUV', 'XAF', 'XOF', 'XPF'
    ) THEN 0
    WHEN v_context.preferred_currency IN ('BHD', 'IQD', 'JOD', 'KWD', 'LYD', 'OMR', 'TND') THEN 3
    ELSE 2
  END;
  IF p_amount <> trunc(p_amount, v_minor_units)
     OR p_amount * power(10::numeric, v_minor_units) > 9000000000000000 THEN
    RAISE EXCEPTION 'Amount has unsupported precision or is outside the permitted range' USING ERRCODE = '22003';
  END IF;
  v_amount_minor := (p_amount * power(10::numeric, v_minor_units))::bigint;

  SELECT count(*), (array_agg(a.id ORDER BY a.created_at))[1]
    INTO v_account_count, v_account_id
  FROM public.financial_accounts AS a
  WHERE a.workspace_id = v_context.workspace_id
    AND a.currency_code = v_context.preferred_currency
    AND a.is_active;
  IF v_account_count <> 1 THEN
    RAISE EXCEPTION 'Exactly one active account in the preferred currency is required' USING ERRCODE = 'P0002';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_context.workspace_id::text || ':' || p_idempotency_key, 0)
  );

  SELECT t.id INTO v_transaction_id
  FROM public.transactions AS t
  WHERE t.workspace_id = v_context.workspace_id
    AND t.source = 'telegram' AND t.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF EXISTS (
      SELECT 1 FROM public.transactions AS t
      WHERE t.id = v_transaction_id
        AND (t.transaction_type <> p_transaction_type
          OR t.amount_minor <> v_amount_minor
          OR t.currency_code <> v_context.preferred_currency
          OR t.description <> v_description)
    ) THEN
      RAISE EXCEPTION 'Idempotency key was already used for different transaction details' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'transaction_id', v_transaction_id,
      'currency_code', v_context.preferred_currency,
      'amount_minor', v_amount_minor,
      'duplicate', true
    );
  END IF;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, idempotency_key, source
  ) VALUES (
    v_context.workspace_id, v_context.user_id, p_transaction_type, v_amount_minor,
    v_context.preferred_currency, now(), v_description, p_idempotency_key, 'telegram'
  )
  RETURNING id INTO v_transaction_id;

  INSERT INTO public.account_entries (
    workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code
  ) VALUES (
    v_context.workspace_id, v_account_id, v_transaction_id, p_transaction_type,
    CASE WHEN p_transaction_type = 'income' THEN v_amount_minor ELSE -v_amount_minor END,
    v_context.preferred_currency
  );

  INSERT INTO public.activity_logs (
    actor_user_id, workspace_id, action, entity_type, entity_id, source, metadata
  ) VALUES (
    v_context.user_id, v_context.workspace_id, 'transaction.posted',
    'transaction', v_transaction_id, 'telegram',
    jsonb_build_object('transaction_type', p_transaction_type, 'currency_code', v_context.preferred_currency)
  );

  RETURN jsonb_build_object(
    'transaction_id', v_transaction_id,
    'currency_code', v_context.preferred_currency,
    'amount_minor', v_amount_minor,
    'duplicate', false
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.bot_get_financial_summary(
  p_telegram_user_id bigint,
  p_period text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
DECLARE
  v_context record;
  v_start timestamptz;
  v_totals jsonb;
  v_transactions jsonb;
BEGIN
  IF p_period NOT IN ('today', 'last7', 'last30') THEN
    RAISE EXCEPTION 'Invalid reporting period' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, false);
  IF v_context.workspace_timezone IS NULL THEN
    RAISE EXCEPTION 'Workspace timezone is not configured' USING ERRCODE = 'P0002';
  END IF;

  v_start := (
    ((now() AT TIME ZONE v_context.workspace_timezone)::date
      - CASE p_period WHEN 'today' THEN 0 WHEN 'last7' THEN 6 ELSE 29 END)::timestamp
    AT TIME ZONE v_context.workspace_timezone
  );

  SELECT coalesce(
    jsonb_agg(jsonb_build_object(
      'transaction_type', totals.transaction_type,
      'currency_code', totals.currency_code,
      'amount_minor', totals.amount_minor,
      'count', totals.transaction_count
    ) ORDER BY totals.currency_code, totals.transaction_type),
    '[]'::jsonb
  ) INTO v_totals
  FROM (
    SELECT t.transaction_type, t.currency_code,
      sum(t.amount_minor)::bigint AS amount_minor, count(*)::integer AS transaction_count
    FROM public.transactions AS t
    WHERE t.workspace_id = v_context.workspace_id
      AND t.status = 'posted'
      AND t.transaction_type IN ('income', 'expense')
      AND t.transaction_date >= v_start
      AND t.transaction_date <= now()
    GROUP BY t.transaction_type, t.currency_code
  ) AS totals;

  SELECT coalesce(jsonb_agg(to_jsonb(recent) ORDER BY recent.transaction_date DESC, recent.id DESC), '[]'::jsonb)
  INTO v_transactions
  FROM (
    SELECT t.id, t.transaction_type, t.amount_minor, t.currency_code,
      t.transaction_date, t.description
    FROM public.transactions AS t
    WHERE t.workspace_id = v_context.workspace_id
      AND t.status = 'posted'
      AND t.transaction_type IN ('income', 'expense')
      AND t.transaction_date >= v_start
      AND t.transaction_date <= now()
    ORDER BY t.transaction_date DESC, t.id DESC
    LIMIT 50
  ) AS recent;

  RETURN jsonb_build_object(
    'period', p_period,
    'timezone', v_context.workspace_timezone,
    'from', v_start,
    'to', now(),
    'totals', v_totals,
    'transactions', v_transactions
  );
END;
$$;

REVOKE ALL ON FUNCTION public.consume_bot_request_nonce(uuid, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bot_post_income_expense(bigint, text, numeric, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bot_get_financial_summary(bigint, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.resolve_telegram_workspace(bigint, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.consume_bot_request_nonce(uuid, timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.bot_post_income_expense(bigint, text, numeric, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.bot_get_financial_summary(bigint, text) TO service_role;
