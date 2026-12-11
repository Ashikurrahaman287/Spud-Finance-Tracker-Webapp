CREATE OR REPLACE FUNCTION private.seed_default_transaction_categories()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
BEGIN
  INSERT INTO public.categories (workspace_id, name, category_type, is_system)
  VALUES
    (NEW.id, 'Salary', 'income', true),
    (NEW.id, 'Business', 'income', true),
    (NEW.id, 'Freelance', 'income', true),
    (NEW.id, 'Investment', 'income', true),
    (NEW.id, 'Gift', 'income', true),
    (NEW.id, 'Other', 'income', true),
    (NEW.id, 'Food', 'expense', true),
    (NEW.id, 'Transportation', 'expense', true),
    (NEW.id, 'Shopping', 'expense', true),
    (NEW.id, 'Education', 'expense', true),
    (NEW.id, 'Bills', 'expense', true),
    (NEW.id, 'Entertainment', 'expense', true),
    (NEW.id, 'Healthcare', 'expense', true),
    (NEW.id, 'Housing', 'expense', true),
    (NEW.id, 'Other', 'expense', true)
  ON CONFLICT DO NOTHING;
  RETURN NEW;
END;
$$;

INSERT INTO public.categories (workspace_id, name, category_type, is_system)
SELECT w.id, defaults.name, defaults.category_type, true
FROM public.workspaces AS w
CROSS JOIN (VALUES
  ('Salary', 'income'),
  ('Business', 'income'),
  ('Freelance', 'income'),
  ('Investment', 'income'),
  ('Gift', 'income'),
  ('Other', 'income'),
  ('Food', 'expense'),
  ('Transportation', 'expense'),
  ('Shopping', 'expense'),
  ('Education', 'expense'),
  ('Bills', 'expense'),
  ('Entertainment', 'expense'),
  ('Healthcare', 'expense'),
  ('Housing', 'expense'),
  ('Other', 'expense')
) AS defaults(name, category_type)
WHERE w.archived_at IS NULL
ON CONFLICT DO NOTHING;

CREATE TRIGGER workspaces_seed_default_transaction_categories
  AFTER INSERT ON public.workspaces
  FOR EACH ROW EXECUTE FUNCTION private.seed_default_transaction_categories();

CREATE OR REPLACE FUNCTION public.bot_get_transaction_categories(
  p_telegram_user_id bigint,
  p_transaction_type text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
DECLARE
  v_context record;
  v_categories jsonb;
BEGIN
  IF p_transaction_type IS NULL OR p_transaction_type NOT IN ('income', 'expense') THEN
    RAISE EXCEPTION 'Invalid transaction type' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, false);

  SELECT coalesce(jsonb_agg(c.name ORDER BY c.name), '[]'::jsonb)
    INTO v_categories
  FROM public.categories AS c
  WHERE c.workspace_id = v_context.workspace_id
    AND c.category_type = p_transaction_type
    AND c.is_active;

  RETURN jsonb_build_object(
    'categories', v_categories,
    'currency_code', v_context.preferred_currency,
    'timezone', v_context.workspace_timezone
  );
END;
$$;

DROP FUNCTION public.bot_post_income_expense(bigint, text, numeric, text, text);

CREATE FUNCTION public.bot_post_income_expense(
  p_telegram_user_id bigint,
  p_transaction_type text,
  p_amount numeric,
  p_category_name text,
  p_description text,
  p_transaction_date date,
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
  v_category_id uuid;
  v_minor_units integer;
  v_amount_minor bigint;
  v_transaction_id uuid;
  v_description text := btrim(coalesce(p_description, ''));
  v_transaction_date timestamptz;
BEGIN
  IF p_transaction_type IS NULL OR p_transaction_type NOT IN ('income', 'expense')
     OR p_amount IS NULL OR p_amount <= 0
     OR p_category_name IS NULL OR length(btrim(p_category_name)) NOT BETWEEN 1 AND 80
     OR length(v_description) > 500
     OR p_transaction_date IS NULL
     OR p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Invalid transaction details' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, true);
  IF v_context.preferred_currency IS NULL THEN
    RAISE EXCEPTION 'Set a preferred currency in web settings first' USING ERRCODE = 'P0002';
  END IF;
  IF v_context.workspace_timezone IS NULL THEN
    RAISE EXCEPTION 'Workspace timezone is not configured' USING ERRCODE = 'P0002';
  END IF;

  v_transaction_date := p_transaction_date::timestamp AT TIME ZONE v_context.workspace_timezone;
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

  SELECT c.id INTO v_category_id
  FROM public.categories AS c
  WHERE c.workspace_id = v_context.workspace_id
    AND c.category_type = p_transaction_type
    AND c.is_active
    AND lower(c.name) = lower(btrim(p_category_name));
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Category is not active for this transaction type and workspace' USING ERRCODE = '22023';
  END IF;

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
          OR t.description <> v_description
          OR t.transaction_date <> v_transaction_date)
    ) OR NOT EXISTS (
      SELECT 1
      FROM public.transaction_splits AS s
      WHERE s.transaction_id = v_transaction_id
        AND s.category_id = v_category_id
        AND s.amount_minor = v_amount_minor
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
    v_context.preferred_currency, v_transaction_date, v_description, p_idempotency_key, 'telegram'
  )
  RETURNING id INTO v_transaction_id;

  INSERT INTO public.transaction_splits (
    transaction_id, workspace_id, category_id, amount_minor, description, split_order
  ) VALUES (
    v_transaction_id, v_context.workspace_id, v_category_id, v_amount_minor,
    nullif(v_description, ''), 1
  );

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
    jsonb_build_object(
      'transaction_type', p_transaction_type,
      'category_id', v_category_id,
      'currency_code', v_context.preferred_currency
    )
  );

  RETURN jsonb_build_object(
    'transaction_id', v_transaction_id,
    'currency_code', v_context.preferred_currency,
    'amount_minor', v_amount_minor,
    'duplicate', false
  );
END;
$$;

REVOKE ALL ON FUNCTION public.bot_get_transaction_categories(bigint, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bot_post_income_expense(bigint, text, numeric, text, text, date, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bot_get_transaction_categories(bigint, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.bot_post_income_expense(bigint, text, numeric, text, text, date, text) TO service_role;