CREATE TABLE public.debt_credit_records (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  created_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  record_type text NOT NULL CHECK (record_type IN ('debt', 'credit')),
  person_name text NOT NULL CHECK (length(btrim(person_name)) BETWEEN 1 AND 120),
  original_principal_minor bigint NOT NULL CHECK (original_principal_minor BETWEEN 1 AND 9000000000000000),
  outstanding_minor bigint NOT NULL CHECK (outstanding_minor BETWEEN 0 AND 9000000000000000),
  currency_code text NOT NULL CHECK (currency_code ~ '^[A-Z]{3}$'),
  description text NOT NULL DEFAULT '' CHECK (length(description) <= 500),
  opened_on date NOT NULL,
  due_on date,
  status text NOT NULL CHECK (status IN ('outstanding', 'partially_settled', 'settled')),
  cash_account_id uuid NOT NULL,
  counterparty_account_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (id, workspace_id),
  UNIQUE (id, workspace_id, currency_code),
  FOREIGN KEY (cash_account_id, workspace_id, currency_code)
    REFERENCES public.financial_accounts (id, workspace_id, currency_code) ON DELETE RESTRICT,
  FOREIGN KEY (counterparty_account_id, workspace_id, currency_code)
    REFERENCES public.financial_accounts (id, workspace_id, currency_code) ON DELETE RESTRICT,
  CHECK (cash_account_id <> counterparty_account_id),
  CHECK (due_on IS NULL OR due_on >= opened_on),
  CHECK (outstanding_minor <= original_principal_minor),
  CHECK (
    (status = 'settled' AND outstanding_minor = 0)
    OR (status = 'outstanding' AND outstanding_minor = original_principal_minor)
    OR (status = 'partially_settled'
      AND outstanding_minor > 0 AND outstanding_minor < original_principal_minor)
  )
);
CREATE INDEX debt_credit_records_workspace_type_status_idx
  ON public.debt_credit_records (workspace_id, record_type, status, updated_at DESC);
CREATE INDEX debt_credit_records_person_idx
  ON public.debt_credit_records (workspace_id, lower(person_name));

CREATE TABLE public.debt_credit_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL,
  obligation_id uuid NOT NULL,
  currency_code text NOT NULL CHECK (currency_code ~ '^[A-Z]{3}$'),
  event_type text NOT NULL CHECK (event_type IN ('opened', 'repayment', 'collection')),
  principal_minor bigint NOT NULL CHECK (principal_minor BETWEEN 1 AND 9000000000000000),
  interest_minor bigint NOT NULL DEFAULT 0 CHECK (interest_minor BETWEEN 0 AND 9000000000000000),
  fees_minor bigint NOT NULL DEFAULT 0 CHECK (fees_minor BETWEEN 0 AND 9000000000000000),
  balance_after_minor bigint NOT NULL CHECK (balance_after_minor BETWEEN 0 AND 9000000000000000),
  status_after text NOT NULL CHECK (status_after IN ('outstanding', 'partially_settled', 'settled')),
  transaction_date timestamptz NOT NULL,
  idempotency_key uuid NOT NULL,
  description text NOT NULL DEFAULT '' CHECK (length(description) <= 500),
  principal_transaction_id uuid NOT NULL,
  interest_transaction_id uuid,
  fee_transaction_id uuid,
  created_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (workspace_id, idempotency_key),
  UNIQUE (principal_transaction_id),
  UNIQUE (interest_transaction_id),
  UNIQUE (fee_transaction_id),
  FOREIGN KEY (obligation_id, workspace_id, currency_code)
    REFERENCES public.debt_credit_records (id, workspace_id, currency_code) ON DELETE RESTRICT,
  FOREIGN KEY (principal_transaction_id, workspace_id, currency_code)
    REFERENCES public.transactions (id, workspace_id, currency_code) ON DELETE RESTRICT,
  FOREIGN KEY (interest_transaction_id, workspace_id, currency_code)
    REFERENCES public.transactions (id, workspace_id, currency_code) ON DELETE RESTRICT,
  FOREIGN KEY (fee_transaction_id, workspace_id, currency_code)
    REFERENCES public.transactions (id, workspace_id, currency_code) ON DELETE RESTRICT,
  CHECK ((interest_minor = 0) = (interest_transaction_id IS NULL)),
  CHECK ((fees_minor = 0) = (fee_transaction_id IS NULL)),
  CHECK (
    (event_type = 'opened' AND interest_minor = 0 AND fees_minor = 0)
    OR (event_type IN ('repayment', 'collection'))
  )
);
CREATE INDEX debt_credit_events_obligation_date_idx
  ON public.debt_credit_events (obligation_id, transaction_date DESC, id DESC);
CREATE INDEX debt_credit_events_workspace_created_idx
  ON public.debt_credit_events (workspace_id, created_at DESC);

ALTER TABLE public.debt_credit_records ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.debt_credit_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.debt_credit_records, public.debt_credit_events FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.debt_credit_records, public.debt_credit_events TO authenticated;

CREATE POLICY debt_credit_records_select_members
  ON public.debt_credit_records FOR SELECT TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY debt_credit_events_select_members
  ON public.debt_credit_events FOR SELECT TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor', 'viewer']));

CREATE TRIGGER debt_credit_records_set_updated_at
  BEFORE UPDATE ON public.debt_credit_records
  FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER debt_credit_events_reject_mutation
  BEFORE UPDATE OR DELETE ON public.debt_credit_events
  FOR EACH ROW EXECUTE FUNCTION private.reject_ledger_mutation();

CREATE OR REPLACE FUNCTION public.bot_create_debt_credit(
  p_telegram_user_id bigint,
  p_record_type text,
  p_person_name text,
  p_amount numeric,
  p_description text,
  p_opened_on date,
  p_due_on date,
  p_idempotency_key uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
DECLARE
  v_context record;
  v_person_name text := btrim(coalesce(p_person_name, ''));
  v_description text := btrim(coalesce(p_description, ''));
  v_minor_units integer;
  v_principal_minor bigint;
  v_cash_account_id uuid;
  v_cash_account_opening_at timestamptz;
  v_cash_account_count integer;
  v_counterparty_account_id uuid;
  v_obligation_id uuid;
  v_transaction_id uuid;
  v_transaction_date timestamptz;
  v_existing_event public.debt_credit_events%ROWTYPE;
BEGIN
  IF p_record_type IS NULL OR p_record_type NOT IN ('debt', 'credit')
     OR length(v_person_name) NOT BETWEEN 1 AND 120
     OR p_amount IS NULL OR p_amount <= 0
     OR length(v_description) > 500
     OR p_opened_on IS NULL
     OR (p_due_on IS NOT NULL AND p_due_on < p_opened_on)
     OR p_idempotency_key IS NULL THEN
    RAISE EXCEPTION 'Invalid debt or credit details' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, true);
  IF v_context.preferred_currency IS NULL OR v_context.workspace_timezone IS NULL THEN
    RAISE EXCEPTION 'Configure a preferred currency and workspace timezone first' USING ERRCODE = 'P0002';
  END IF;

  v_transaction_date := p_opened_on::timestamp AT TIME ZONE v_context.workspace_timezone;
  IF p_opened_on > (now() AT TIME ZONE v_context.workspace_timezone)::date THEN
    RAISE EXCEPTION 'Opening date cannot be in the future' USING ERRCODE = '22023';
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
    RAISE EXCEPTION 'Amount has unsupported precision or exceeds the ledger limit' USING ERRCODE = '22003';
  END IF;
  v_principal_minor := (p_amount * power(10::numeric, v_minor_units))::bigint;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_context.workspace_id::text || ':' || p_idempotency_key::text, 0)
  );
  SELECT e.* INTO v_existing_event
  FROM public.debt_credit_events AS e
  WHERE e.workspace_id = v_context.workspace_id
    AND e.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    SELECT r.id INTO v_obligation_id
    FROM public.debt_credit_records AS r
    WHERE r.id = v_existing_event.obligation_id
      AND r.record_type = p_record_type
      AND r.person_name = v_person_name
      AND r.original_principal_minor = v_principal_minor
      AND r.currency_code = v_context.preferred_currency
      AND r.description = v_description
      AND r.opened_on = p_opened_on
      AND r.due_on IS NOT DISTINCT FROM p_due_on;
    IF NOT FOUND OR v_existing_event.event_type <> 'opened' THEN
      RAISE EXCEPTION 'Idempotency key already used for different details' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'id', v_obligation_id,
      'record_type', p_record_type,
      'person_name', v_person_name,
      'original_principal_minor', v_principal_minor,
      'balance_minor', v_existing_event.balance_after_minor,
      'currency_code', v_context.preferred_currency,
      'opened_on', p_opened_on,
      'due_on', p_due_on,
      'status', v_existing_event.status_after,
      'duplicate', true
    );
  END IF;

  SELECT count(*), (array_agg(a.id ORDER BY a.created_at))[1],
         (array_agg(a.opening_at ORDER BY a.created_at))[1]
    INTO v_cash_account_count, v_cash_account_id, v_cash_account_opening_at
  FROM public.financial_accounts AS a
  WHERE a.workspace_id = v_context.workspace_id
    AND a.currency_code = v_context.preferred_currency
    AND a.is_active;
  IF v_cash_account_count <> 1 THEN
    RAISE EXCEPTION 'Exactly one active account in the preferred currency is required' USING ERRCODE = 'P0002';
  END IF;
  IF v_transaction_date < v_cash_account_opening_at THEN
    RAISE EXCEPTION 'Opening date precedes the active account opening date' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.financial_accounts (
    workspace_id, name, account_type, account_class, currency_code,
    opening_at, is_active, description
  ) VALUES (
    v_context.workspace_id,
    left(CASE WHEN p_record_type = 'debt' THEN 'Debt payable: ' ELSE 'Receivable: ' END || v_person_name, 100),
    CASE WHEN p_record_type = 'debt' THEN 'liability' ELSE 'other_asset' END,
    CASE WHEN p_record_type = 'debt' THEN 'liability' ELSE 'asset' END,
    v_context.preferred_currency,
    v_transaction_date,
    false,
    'Telegram-managed debt/credit counterparty ledger account'
  ) RETURNING id INTO v_counterparty_account_id;

  INSERT INTO public.debt_credit_records (
    workspace_id, created_by, record_type, person_name, original_principal_minor,
    outstanding_minor, currency_code, description, opened_on, due_on, status,
    cash_account_id, counterparty_account_id
  ) VALUES (
    v_context.workspace_id, v_context.user_id, p_record_type, v_person_name,
    v_principal_minor, v_principal_minor, v_context.preferred_currency,
    v_description, p_opened_on, p_due_on, 'outstanding',
    v_cash_account_id, v_counterparty_account_id
  ) RETURNING id INTO v_obligation_id;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, idempotency_key, source
  ) VALUES (
    v_context.workspace_id, v_context.user_id, 'transfer', v_principal_minor,
    v_context.preferred_currency, v_transaction_date,
    CASE WHEN p_record_type = 'debt' THEN 'Borrowed from ' ELSE 'Lent to ' END || v_person_name,
    'ob:' || p_idempotency_key::text || ':principal', 'telegram'
  ) RETURNING id INTO v_transaction_id;

  INSERT INTO public.account_entries (
    workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code
  ) VALUES
    (v_context.workspace_id, v_cash_account_id, v_transaction_id, 'transfer',
      CASE WHEN p_record_type = 'debt' THEN v_principal_minor ELSE -v_principal_minor END,
      v_context.preferred_currency),
    (v_context.workspace_id, v_counterparty_account_id, v_transaction_id, 'transfer',
      CASE WHEN p_record_type = 'debt' THEN -v_principal_minor ELSE v_principal_minor END,
      v_context.preferred_currency);

  INSERT INTO public.debt_credit_events (
    workspace_id, obligation_id, currency_code, event_type, principal_minor,
    balance_after_minor, status_after, transaction_date, idempotency_key,
    description, principal_transaction_id, created_by
  ) VALUES (
    v_context.workspace_id, v_obligation_id, v_context.preferred_currency,
    'opened', v_principal_minor, v_principal_minor, 'outstanding',
    v_transaction_date, p_idempotency_key, v_description, v_transaction_id,
    v_context.user_id
  );

  INSERT INTO public.activity_logs (
    actor_user_id, workspace_id, action, entity_type, entity_id, source, metadata
  ) VALUES (
    v_context.user_id, v_context.workspace_id, 'debt_credit.opened',
    'debt_credit', v_obligation_id, 'telegram',
    jsonb_build_object('record_type', p_record_type, 'principal_minor', v_principal_minor)
  );

  RETURN jsonb_build_object(
    'id', v_obligation_id,
    'record_type', p_record_type,
    'person_name', v_person_name,
    'original_principal_minor', v_principal_minor,
    'balance_minor', v_principal_minor,
    'currency_code', v_context.preferred_currency,
    'opened_on', p_opened_on,
    'due_on', p_due_on,
    'status', 'outstanding',
    'duplicate', false
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.bot_settle_debt_credit(
  p_telegram_user_id bigint,
  p_obligation_id uuid,
  p_principal_amount numeric,
  p_interest_amount numeric,
  p_fees_amount numeric,
  p_event_date date,
  p_idempotency_key uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
DECLARE
  v_context record;
  v_record public.debt_credit_records%ROWTYPE;
  v_existing_event public.debt_credit_events%ROWTYPE;
  v_minor_units integer;
  v_principal_minor bigint;
  v_interest_minor bigint;
  v_fees_minor bigint;
  v_balance_after bigint;
  v_status_after text;
  v_event_date timestamptz;
  v_principal_transaction_id uuid;
  v_interest_transaction_id uuid;
  v_fee_transaction_id uuid;
  v_income_or_expense text;
  v_interest_description text;
  v_fee_description text;
BEGIN
  IF p_obligation_id IS NULL OR p_principal_amount IS NULL OR p_principal_amount <= 0
     OR coalesce(p_interest_amount, 0) < 0 OR coalesce(p_fees_amount, 0) < 0
     OR p_event_date IS NULL OR p_idempotency_key IS NULL THEN
    RAISE EXCEPTION 'Invalid repayment or collection details' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, true);
  IF v_context.preferred_currency IS NULL OR v_context.workspace_timezone IS NULL THEN
    RAISE EXCEPTION 'Configure a preferred currency and workspace timezone first' USING ERRCODE = 'P0002';
  END IF;
  v_event_date := p_event_date::timestamp AT TIME ZONE v_context.workspace_timezone;

  v_minor_units := CASE
    WHEN v_context.preferred_currency IN (
      'BIF', 'CLP', 'DJF', 'GNF', 'ISK', 'JPY', 'KMF', 'KRW',
      'PYG', 'RWF', 'UGX', 'UYI', 'VND', 'VUV', 'XAF', 'XOF', 'XPF'
    ) THEN 0
    WHEN v_context.preferred_currency IN ('BHD', 'IQD', 'JOD', 'KWD', 'LYD', 'OMR', 'TND') THEN 3
    ELSE 2
  END;
  IF p_principal_amount <> trunc(p_principal_amount, v_minor_units)
     OR coalesce(p_interest_amount, 0) <> trunc(coalesce(p_interest_amount, 0), v_minor_units)
     OR coalesce(p_fees_amount, 0) <> trunc(coalesce(p_fees_amount, 0), v_minor_units)
     OR p_principal_amount * power(10::numeric, v_minor_units) > 9000000000000000
     OR coalesce(p_interest_amount, 0) * power(10::numeric, v_minor_units) > 9000000000000000
     OR coalesce(p_fees_amount, 0) * power(10::numeric, v_minor_units) > 9000000000000000 THEN
    RAISE EXCEPTION 'Amount has unsupported precision or exceeds the ledger limit' USING ERRCODE = '22003';
  END IF;
  v_principal_minor := (p_principal_amount * power(10::numeric, v_minor_units))::bigint;
  v_interest_minor := (coalesce(p_interest_amount, 0) * power(10::numeric, v_minor_units))::bigint;
  v_fees_minor := (coalesce(p_fees_amount, 0) * power(10::numeric, v_minor_units))::bigint;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_context.workspace_id::text || ':' || p_idempotency_key::text, 0)
  );
  SELECT e.* INTO v_existing_event
  FROM public.debt_credit_events AS e
  WHERE e.workspace_id = v_context.workspace_id
    AND e.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_existing_event.obligation_id <> p_obligation_id
       OR v_existing_event.principal_minor <> v_principal_minor
       OR v_existing_event.interest_minor <> v_interest_minor
       OR v_existing_event.fees_minor <> v_fees_minor
       OR v_existing_event.transaction_date <> v_event_date THEN
      RAISE EXCEPTION 'Idempotency key already used for different details' USING ERRCODE = '23505';
    END IF;
    SELECT r.* INTO v_record
    FROM public.debt_credit_records AS r
    WHERE r.id = v_existing_event.obligation_id
      AND r.workspace_id = v_context.workspace_id;
    RETURN jsonb_build_object(
      'event_id', v_existing_event.id,
      'id', v_record.id,
      'record_type', v_record.record_type,
      'person_name', v_record.person_name,
      'original_principal_minor', v_record.original_principal_minor,
      'principal_minor', v_existing_event.principal_minor,
      'interest_minor', v_existing_event.interest_minor,
      'fees_minor', v_existing_event.fees_minor,
      'balance_minor', v_record.outstanding_minor,
      'currency_code', v_record.currency_code,
      'status', v_record.status,
      'duplicate', true
    );
  END IF;

  SELECT r.* INTO v_record
  FROM public.debt_credit_records AS r
  WHERE r.id = p_obligation_id AND r.workspace_id = v_context.workspace_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Debt or credit record was not found' USING ERRCODE = '42501';
  END IF;
  IF p_event_date < v_record.opened_on
     OR p_event_date > (now() AT TIME ZONE v_context.workspace_timezone)::date THEN
    RAISE EXCEPTION 'Settlement date must be between the opening date and today' USING ERRCODE = '22023';
  END IF;
  IF v_principal_minor > v_record.outstanding_minor THEN
    RAISE EXCEPTION 'Principal settlement exceeds the outstanding balance' USING ERRCODE = '22023';
  END IF;
  IF v_record.status = 'settled' THEN
    RAISE EXCEPTION 'Debt or credit record is already settled' USING ERRCODE = '22023';
  END IF;

  v_balance_after := v_record.outstanding_minor - v_principal_minor;
  v_status_after := CASE
    WHEN v_balance_after = 0 THEN 'settled'
    WHEN v_balance_after = v_record.original_principal_minor THEN 'outstanding'
    ELSE 'partially_settled'
  END;
  v_income_or_expense := CASE WHEN v_record.record_type = 'debt' THEN 'expense' ELSE 'income' END;
  v_interest_description := CASE
    WHEN v_record.record_type = 'debt' THEN 'Interest paid to ' || v_record.person_name
    ELSE 'Interest received from ' || v_record.person_name
  END;
  v_fee_description := CASE
    WHEN v_record.record_type = 'debt' THEN 'Fee paid to ' || v_record.person_name
    ELSE 'Fee received from ' || v_record.person_name
  END;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, idempotency_key, source
  ) VALUES (
    v_context.workspace_id, v_context.user_id, 'transfer', v_principal_minor,
    v_record.currency_code, v_event_date,
    CASE WHEN v_record.record_type = 'debt' THEN 'Repayment to ' ELSE 'Collection from ' END || v_record.person_name,
    'ob:' || p_idempotency_key::text || ':principal', 'telegram'
  ) RETURNING id INTO v_principal_transaction_id;

  INSERT INTO public.account_entries (
    workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code
  ) VALUES
    (v_context.workspace_id, v_record.cash_account_id, v_principal_transaction_id, 'transfer',
      CASE WHEN v_record.record_type = 'debt' THEN -v_principal_minor ELSE v_principal_minor END,
      v_record.currency_code),
    (v_context.workspace_id, v_record.counterparty_account_id, v_principal_transaction_id, 'transfer',
      CASE WHEN v_record.record_type = 'debt' THEN v_principal_minor ELSE -v_principal_minor END,
      v_record.currency_code);

  IF v_interest_minor > 0 THEN
    INSERT INTO public.transactions (
      workspace_id, created_by, transaction_type, amount_minor, currency_code,
      transaction_date, description, idempotency_key, source
    ) VALUES (
      v_context.workspace_id, v_context.user_id, v_income_or_expense, v_interest_minor,
      v_record.currency_code, v_event_date, v_interest_description,
      'ob:' || p_idempotency_key::text || ':interest', 'telegram'
    ) RETURNING id INTO v_interest_transaction_id;
    INSERT INTO public.account_entries (
      workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code
    ) VALUES (
      v_context.workspace_id, v_record.cash_account_id, v_interest_transaction_id,
      v_income_or_expense,
      CASE WHEN v_income_or_expense = 'income' THEN v_interest_minor ELSE -v_interest_minor END,
      v_record.currency_code
    );
  END IF;

  IF v_fees_minor > 0 THEN
    INSERT INTO public.transactions (
      workspace_id, created_by, transaction_type, amount_minor, currency_code,
      transaction_date, description, idempotency_key, source
    ) VALUES (
      v_context.workspace_id, v_context.user_id, v_income_or_expense, v_fees_minor,
      v_record.currency_code, v_event_date, v_fee_description,
      'ob:' || p_idempotency_key::text || ':fees', 'telegram'
    ) RETURNING id INTO v_fee_transaction_id;
    INSERT INTO public.account_entries (
      workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code
    ) VALUES (
      v_context.workspace_id, v_record.cash_account_id, v_fee_transaction_id,
      v_income_or_expense,
      CASE WHEN v_income_or_expense = 'income' THEN v_fees_minor ELSE -v_fees_minor END,
      v_record.currency_code
    );
  END IF;

  UPDATE public.debt_credit_records
  SET outstanding_minor = v_balance_after, status = v_status_after
  WHERE id = v_record.id AND workspace_id = v_context.workspace_id;

  INSERT INTO public.debt_credit_events (
    workspace_id, obligation_id, currency_code, event_type, principal_minor,
    interest_minor, fees_minor, balance_after_minor, status_after, transaction_date,
    idempotency_key, description, principal_transaction_id,
    interest_transaction_id, fee_transaction_id, created_by
  ) VALUES (
    v_context.workspace_id, v_record.id, v_record.currency_code,
    CASE WHEN v_record.record_type = 'debt' THEN 'repayment' ELSE 'collection' END,
    v_principal_minor, v_interest_minor, v_fees_minor, v_balance_after,
    v_status_after, v_event_date, p_idempotency_key, '',
    v_principal_transaction_id, v_interest_transaction_id, v_fee_transaction_id,
    v_context.user_id
  );

  INSERT INTO public.activity_logs (
    actor_user_id, workspace_id, action, entity_type, entity_id, source, metadata
  ) VALUES (
    v_context.user_id, v_context.workspace_id, 'debt_credit.settled',
    'debt_credit', v_record.id, 'telegram',
    jsonb_build_object(
      'record_type', v_record.record_type,
      'principal_minor', v_principal_minor,
      'interest_minor', v_interest_minor,
      'fees_minor', v_fees_minor,
      'balance_after_minor', v_balance_after
    )
  );

  RETURN jsonb_build_object(
    'event_id', (SELECT e.id FROM public.debt_credit_events AS e
      WHERE e.workspace_id = v_context.workspace_id AND e.idempotency_key = p_idempotency_key),
    'id', v_record.id,
    'record_type', v_record.record_type,
    'person_name', v_record.person_name,
    'original_principal_minor', v_record.original_principal_minor,
    'principal_minor', v_principal_minor,
    'interest_minor', v_interest_minor,
    'fees_minor', v_fees_minor,
    'balance_minor', v_balance_after,
    'currency_code', v_record.currency_code,
    'status', v_status_after,
    'duplicate', false
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.bot_get_debt_credit(
  p_telegram_user_id bigint,
  p_record_type text,
  p_obligation_id uuid DEFAULT NULL,
  p_include_history boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
DECLARE
  v_context record;
  v_record jsonb;
  v_records jsonb;
  v_events jsonb;
BEGIN
  IF p_record_type IS NULL OR p_record_type NOT IN ('debt', 'credit') THEN
    RAISE EXCEPTION 'Invalid debt or credit type' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, false);

  IF p_obligation_id IS NULL THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', r.id,
      'record_type', r.record_type,
      'person_name', r.person_name,
      'original_principal_minor', r.original_principal_minor,
      'balance_minor', r.outstanding_minor,
      'currency_code', r.currency_code,
      'description', r.description,
      'opened_on', r.opened_on,
      'due_on', r.due_on,
      'status', r.status
    ) ORDER BY r.updated_at DESC, r.id), '[]'::jsonb)
    INTO v_records
    FROM public.debt_credit_records AS r
    WHERE r.workspace_id = v_context.workspace_id
      AND r.record_type = p_record_type
      AND r.outstanding_minor > 0;
    RETURN jsonb_build_object(
      'record_type', p_record_type,
      'currency_code', v_context.preferred_currency,
      'timezone', v_context.workspace_timezone,
      'records', v_records
    );
  END IF;

  SELECT jsonb_build_object(
    'id', r.id,
    'record_type', r.record_type,
    'person_name', r.person_name,
    'original_principal_minor', r.original_principal_minor,
    'balance_minor', r.outstanding_minor,
    'currency_code', r.currency_code,
    'description', r.description,
    'opened_on', r.opened_on,
    'due_on', r.due_on,
    'status', r.status
  ) INTO v_record
  FROM public.debt_credit_records AS r
  WHERE r.id = p_obligation_id
    AND r.workspace_id = v_context.workspace_id
    AND r.record_type = p_record_type;
  IF v_record IS NULL THEN
    RETURN jsonb_build_object('record', NULL, 'events', '[]'::jsonb);
  END IF;

  IF p_include_history THEN
    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', e.id,
      'event_type', e.event_type,
      'principal_minor', e.principal_minor,
      'interest_minor', e.interest_minor,
      'fees_minor', e.fees_minor,
      'balance_after_minor', e.balance_after_minor,
      'status_after', e.status_after,
      'transaction_date', e.transaction_date
    ) ORDER BY e.transaction_date, e.created_at), '[]'::jsonb)
    INTO v_events
    FROM public.debt_credit_events AS e
    WHERE e.obligation_id = p_obligation_id
      AND e.workspace_id = v_context.workspace_id;
  ELSE
    v_events := '[]'::jsonb;
  END IF;

  RETURN jsonb_build_object(
    'record', v_record,
    'events', v_events,
    'timezone', v_context.workspace_timezone
  );
END;
$$;

REVOKE ALL ON FUNCTION public.bot_create_debt_credit(bigint, text, text, numeric, text, date, date, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bot_settle_debt_credit(bigint, uuid, numeric, numeric, numeric, date, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bot_get_debt_credit(bigint, text, uuid, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bot_create_debt_credit(bigint, text, text, numeric, text, date, date, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.bot_settle_debt_credit(bigint, uuid, numeric, numeric, numeric, date, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.bot_get_debt_credit(bigint, text, uuid, boolean) TO service_role;