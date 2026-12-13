CREATE TABLE private.financial_account_idempotency (
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  idempotency_key text NOT NULL CHECK (length(idempotency_key) BETWEEN 1 AND 200),
  request_payload jsonb NOT NULL CHECK (jsonb_typeof(request_payload) = 'object'),
  account_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, idempotency_key),
  FOREIGN KEY (account_id, workspace_id)
    REFERENCES public.financial_accounts (id, workspace_id) ON DELETE RESTRICT
);

ALTER TABLE private.financial_account_idempotency ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.financial_account_idempotency FROM PUBLIC, anon, authenticated;

ALTER FUNCTION private.assert_transaction_integrity_trigger() SECURITY DEFINER;
ALTER FUNCTION private.assert_transaction_integrity_trigger() SET row_security = off;

CREATE TABLE private.debt_credit_creation_idempotency (
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  idempotency_key uuid NOT NULL,
  operation_source text NOT NULL CHECK (operation_source IN ('web', 'telegram')),
  created_by uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  request_payload jsonb NOT NULL CHECK (jsonb_typeof(request_payload) = 'object'),
  obligation_id uuid NOT NULL REFERENCES public.debt_credit_records (id) ON DELETE RESTRICT,
  opening_event_id uuid NOT NULL REFERENCES public.debt_credit_events (id) ON DELETE RESTRICT,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, idempotency_key)
);

ALTER TABLE private.debt_credit_creation_idempotency ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.debt_credit_creation_idempotency FROM PUBLIC, anon, authenticated;

INSERT INTO private.debt_credit_creation_idempotency (
  workspace_id, idempotency_key, operation_source, created_by, request_payload,
  obligation_id, opening_event_id
)
SELECT
  e.workspace_id,
  e.idempotency_key,
  t.source,
  e.created_by,
  jsonb_build_object(
    'record_type', r.record_type,
    'person_name', r.person_name,
    'principal_minor', e.principal_minor,
    'currency_code', e.currency_code,
    'description', e.description,
    'opened_on', r.opened_on,
    'due_on', r.due_on
  ),
  r.id,
  e.id
FROM public.debt_credit_events AS e
JOIN public.debt_credit_records AS r
  ON r.id = e.obligation_id AND r.workspace_id = e.workspace_id
JOIN public.transactions AS t
  ON t.id = e.principal_transaction_id AND t.workspace_id = e.workspace_id
WHERE e.event_type = 'opened'
  AND e.created_by IS NOT NULL
  AND r.created_by = e.created_by
  AND r.updated_at = e.created_at
  AND t.source IN ('web', 'telegram')
  AND NOT EXISTS (
    SELECT 1
    FROM public.activity_logs AS a
    WHERE a.action = 'debt_credit.updated'
      AND a.entity_type = 'debt_credit'
      AND a.entity_id = r.id
  );

CREATE OR REPLACE FUNCTION private.transaction_splits_match(
  p_transaction_id uuid,
  p_requested_splits jsonb
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
DECLARE
  v_requested_count bigint;
  v_stored_count bigint;
BEGIN
  IF jsonb_typeof(coalesce(p_requested_splits, '[]'::jsonb)) <> 'array' THEN
    RETURN false;
  END IF;

  SELECT count(*) INTO v_requested_count
  FROM jsonb_to_recordset(coalesce(p_requested_splits, '[]'::jsonb))
    AS x(category_id uuid, amount_minor bigint, description text, split_order integer);
  SELECT count(*) INTO v_stored_count
  FROM public.transaction_splits
  WHERE transaction_id = p_transaction_id;

  IF v_requested_count <> v_stored_count THEN
    RETURN false;
  END IF;

  RETURN NOT EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(coalesce(p_requested_splits, '[]'::jsonb))
      AS x(category_id uuid, amount_minor bigint, description text, split_order integer)
    WHERE NOT EXISTS (
      SELECT 1
      FROM public.transaction_splits AS s
      WHERE s.transaction_id = p_transaction_id
        AND s.category_id IS NOT DISTINCT FROM x.category_id
        AND s.amount_minor IS NOT DISTINCT FROM x.amount_minor
        AND s.description IS NOT DISTINCT FROM x.description
        AND s.split_order IS NOT DISTINCT FROM x.split_order
    )
  ) AND NOT EXISTS (
    SELECT 1
    FROM public.transaction_splits AS s
    WHERE s.transaction_id = p_transaction_id
      AND NOT EXISTS (
        SELECT 1
        FROM jsonb_to_recordset(coalesce(p_requested_splits, '[]'::jsonb))
          AS x(category_id uuid, amount_minor bigint, description text, split_order integer)
        WHERE s.category_id IS NOT DISTINCT FROM x.category_id
          AND s.amount_minor IS NOT DISTINCT FROM x.amount_minor
          AND s.description IS NOT DISTINCT FROM x.description
          AND s.split_order IS NOT DISTINCT FROM x.split_order
      )
  );
END;
$$;

REVOKE ALL ON FUNCTION private.transaction_splits_match(uuid, jsonb) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.create_financial_account(
  p_workspace_id uuid,
  p_name text,
  p_account_type text,
  p_account_class text,
  p_currency_code text,
  p_opening_balance_minor bigint,
  p_description text DEFAULT NULL,
  p_idempotency_key text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_account_id uuid;
  v_existing_account_id uuid;
  v_existing_request jsonb;
  v_request jsonb;
  v_description text := nullif(btrim(coalesce(p_description, '')), '');
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 100
     OR p_account_type NOT IN ('cash','bank','mobile_wallet','savings','credit_card','liability','other_asset')
     OR p_account_class NOT IN ('asset','liability')
     OR p_currency_code IS NULL OR p_currency_code !~ '^[A-Z]{3}$'
     OR p_opening_balance_minor IS NULL OR abs(p_opening_balance_minor) > 9000000000000000
     OR (p_description IS NOT NULL AND length(p_description) > 500)
     OR (p_idempotency_key IS NOT NULL
       AND length(p_idempotency_key) NOT BETWEEN 1 AND 200)
     OR (p_account_type IN ('credit_card','liability') AND p_account_class <> 'liability')
     OR (p_account_type NOT IN ('credit_card','liability') AND p_account_class <> 'asset') THEN
    RAISE EXCEPTION 'Invalid account values' USING ERRCODE = '22023';
  END IF;

  IF p_idempotency_key IS NOT NULL THEN
    v_request := jsonb_build_object(
      'name', btrim(p_name),
      'account_type', p_account_type,
      'account_class', p_account_class,
      'currency_code', p_currency_code,
      'opening_balance_minor', p_opening_balance_minor,
      'description', v_description
    );
    PERFORM pg_advisory_xact_lock(
      hashtextextended(p_workspace_id::text || ':account:' || p_idempotency_key, 0)
    );
    SELECT request_payload, account_id
      INTO v_existing_request, v_existing_account_id
    FROM private.financial_account_idempotency
    WHERE workspace_id = p_workspace_id AND idempotency_key = p_idempotency_key;
    IF FOUND THEN
      IF v_existing_request <> v_request THEN
        RAISE EXCEPTION 'Idempotency key already used for different account details'
          USING ERRCODE = '23505';
      END IF;
      RETURN v_existing_account_id;
    END IF;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.financial_accounts
    WHERE workspace_id = p_workspace_id AND is_active
      AND lower(name) = lower(btrim(p_name))
  ) THEN
    RAISE EXCEPTION 'An active account with this name already exists' USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.financial_accounts (
    workspace_id, name, account_type, account_class, currency_code,
    opening_balance_minor, description
  ) VALUES (
    p_workspace_id, btrim(p_name), p_account_type, p_account_class,
    p_currency_code, p_opening_balance_minor, v_description
  ) RETURNING id INTO v_account_id;

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, p_workspace_id, 'account.created', 'financial_account', v_account_id, 'web');

  IF p_idempotency_key IS NOT NULL THEN
    INSERT INTO private.financial_account_idempotency (
      workspace_id, idempotency_key, request_payload, account_id
    ) VALUES (
      p_workspace_id, p_idempotency_key, v_request, v_account_id
    );
  END IF;

  RETURN v_account_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.post_income_expense(
  p_workspace_id uuid,
  p_account_id uuid,
  p_transaction_type text,
  p_amount_minor bigint,
  p_currency_code text,
  p_transaction_date timestamptz,
  p_description text,
  p_notes text,
  p_idempotency_key text,
  p_splits jsonb,
  p_payment_method_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_transaction_id uuid;
  v_existing public.transactions%ROWTYPE;
  v_opening_at timestamptz;
  v_split_total numeric;
  v_split_count integer;
  v_splits jsonb := coalesce(p_splits, '[]'::jsonb);
  v_description text := coalesce(p_description, '');
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_transaction_type IS NULL OR p_transaction_type NOT IN ('income', 'expense') THEN
    RAISE EXCEPTION 'Only income or expense can be posted by this operation' USING ERRCODE = '22023';
  END IF;
  IF p_amount_minor IS NULL OR p_amount_minor < 1 OR p_amount_minor > 9000000000000000 THEN
    RAISE EXCEPTION 'Amount is outside the permitted range' USING ERRCODE = '22003';
  END IF;
  IF p_currency_code IS NULL OR p_currency_code !~ '^[A-Z]{3}$'
     OR p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Invalid currency or idempotency key' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(v_splits) <> 'array' OR jsonb_array_length(v_splits) > 100 THEN
    RAISE EXCEPTION 'Splits must be an array containing at most 100 entries' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_to_recordset(v_splits)
      AS x(category_id uuid, amount_minor bigint, description text, split_order integer)
    WHERE x.category_id IS NULL OR x.amount_minor IS NULL OR x.split_order IS NULL
      OR x.amount_minor < 1 OR x.amount_minor > 9000000000000000 OR x.split_order < 1
  ) THEN
    RAISE EXCEPTION 'Invalid transaction split' USING ERRCODE = '22023';
  END IF;

  SELECT count(*), coalesce(sum(x.amount_minor), 0)
    INTO v_split_count, v_split_total
  FROM jsonb_to_recordset(v_splits)
    AS x(category_id uuid, amount_minor bigint, description text, split_order integer);
  IF v_split_count > 0 AND v_split_total <> p_amount_minor THEN
    RAISE EXCEPTION 'Split amounts must equal transaction amount' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(p_workspace_id::text || ':web:' || p_idempotency_key, 0)
  );
  SELECT * INTO v_existing
  FROM public.transactions
  WHERE workspace_id = p_workspace_id AND source = 'web'
    AND idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_existing.created_by IS DISTINCT FROM v_user_id
       OR v_existing.transaction_type IS DISTINCT FROM p_transaction_type
       OR v_existing.amount_minor IS DISTINCT FROM p_amount_minor
       OR v_existing.currency_code IS DISTINCT FROM p_currency_code
       OR (p_transaction_date IS NOT NULL
         AND v_existing.transaction_date IS DISTINCT FROM p_transaction_date)
       OR v_existing.description IS DISTINCT FROM v_description
       OR v_existing.notes IS DISTINCT FROM p_notes
       OR v_existing.payment_method_id IS DISTINCT FROM p_payment_method_id
       OR (SELECT count(*) FROM public.account_entries
           WHERE transaction_id = v_existing.id) <> 1
       OR NOT EXISTS (
         SELECT 1 FROM public.account_entries AS e
         WHERE e.transaction_id = v_existing.id
           AND e.workspace_id = p_workspace_id
           AND e.account_id = p_account_id
           AND e.entry_type = p_transaction_type
           AND e.currency_code = p_currency_code
           AND e.amount_minor = CASE
             WHEN p_transaction_type = 'income' THEN p_amount_minor ELSE -p_amount_minor
           END
       )
       OR NOT private.transaction_splits_match(v_existing.id, v_splits) THEN
      RAISE EXCEPTION 'Idempotency key already used for different transaction details'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_existing.id;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(v_splits)
      AS x(category_id uuid, amount_minor bigint, description text, split_order integer)
    LEFT JOIN public.categories AS c
      ON c.id = x.category_id AND c.workspace_id = p_workspace_id
    WHERE c.id IS NULL OR c.category_type <> p_transaction_type OR NOT c.is_active
  ) THEN
    RAISE EXCEPTION 'Split categories must be active and belong to this workspace and transaction type' USING ERRCODE = '42501';
  END IF;

  SELECT a.opening_at INTO v_opening_at
  FROM public.financial_accounts AS a
  WHERE a.id = p_account_id AND a.workspace_id = p_workspace_id
    AND a.currency_code = p_currency_code AND a.is_active
  FOR KEY SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active account with matching workspace and currency is required' USING ERRCODE = '42501';
  END IF;
  IF coalesce(p_transaction_date, now()) < v_opening_at THEN
    RAISE EXCEPTION 'Transaction date precedes account opening date' USING ERRCODE = '22023';
  END IF;
  IF p_payment_method_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.payment_methods AS pm
    WHERE pm.id = p_payment_method_id AND pm.workspace_id = p_workspace_id AND pm.is_active
  ) THEN
    RAISE EXCEPTION 'Payment method must be active in this workspace' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, notes, idempotency_key, source, payment_method_id
  ) VALUES (
    p_workspace_id, v_user_id, p_transaction_type, p_amount_minor, p_currency_code,
    coalesce(p_transaction_date, now()), v_description, p_notes,
    p_idempotency_key, 'web', p_payment_method_id
  ) RETURNING id INTO v_transaction_id;

  INSERT INTO public.transaction_splits (
    transaction_id, workspace_id, category_id, amount_minor, description, split_order
  )
  SELECT v_transaction_id, p_workspace_id, x.category_id, x.amount_minor, x.description, x.split_order
  FROM jsonb_to_recordset(v_splits)
    AS x(category_id uuid, amount_minor bigint, description text, split_order integer);

  INSERT INTO public.account_entries (
    workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code
  ) VALUES (
    p_workspace_id, p_account_id, v_transaction_id, p_transaction_type,
    CASE WHEN p_transaction_type = 'income' THEN p_amount_minor ELSE -p_amount_minor END,
    p_currency_code
  );

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, p_workspace_id, 'transaction.posted', 'transaction', v_transaction_id, 'web');

  RETURN v_transaction_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.post_transfer(
  p_workspace_id uuid,
  p_source_account_id uuid,
  p_destination_account_id uuid,
  p_amount_minor bigint,
  p_transaction_date timestamptz,
  p_description text,
  p_idempotency_key text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_currency text;
  v_source_opening timestamptz;
  v_destination_opening timestamptz;
  v_transaction_id uuid;
  v_existing public.transactions%ROWTYPE;
  v_transaction_date timestamptz := coalesce(p_transaction_date, now());
  v_description text := coalesce(p_description, '');
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_source_account_id IS NULL OR p_destination_account_id IS NULL
     OR p_source_account_id = p_destination_account_id THEN
    RAISE EXCEPTION 'Transfer accounts must be different' USING ERRCODE = '22023';
  END IF;
  IF p_amount_minor IS NULL OR p_amount_minor < 1 OR p_amount_minor > 9000000000000000
     OR p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Invalid transfer amount or idempotency key' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(p_workspace_id::text || ':web:' || p_idempotency_key, 0)
  );
  SELECT * INTO v_existing
  FROM public.transactions
  WHERE workspace_id = p_workspace_id AND source = 'web'
    AND idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_existing.created_by IS DISTINCT FROM v_user_id
       OR v_existing.transaction_type IS DISTINCT FROM 'transfer'
       OR v_existing.amount_minor IS DISTINCT FROM p_amount_minor
       OR v_existing.description IS DISTINCT FROM v_description
       OR (p_transaction_date IS NOT NULL
         AND v_existing.transaction_date IS DISTINCT FROM p_transaction_date)
       OR (SELECT count(*) FROM public.account_entries
           WHERE transaction_id = v_existing.id) <> 2
       OR NOT EXISTS (
         SELECT 1 FROM public.account_entries AS e
         WHERE e.transaction_id = v_existing.id AND e.workspace_id = p_workspace_id
           AND e.account_id = p_source_account_id AND e.entry_type = 'transfer'
           AND e.amount_minor = -p_amount_minor AND e.currency_code = v_existing.currency_code
       )
       OR NOT EXISTS (
         SELECT 1 FROM public.account_entries AS e
         WHERE e.transaction_id = v_existing.id AND e.workspace_id = p_workspace_id
           AND e.account_id = p_destination_account_id AND e.entry_type = 'transfer'
           AND e.amount_minor = p_amount_minor AND e.currency_code = v_existing.currency_code
       ) THEN
      RAISE EXCEPTION 'Idempotency key already used for different transfer details'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_existing.id;
  END IF;

  SELECT a.currency_code, a.opening_at INTO v_currency, v_source_opening
  FROM public.financial_accounts AS a
  WHERE a.id = p_source_account_id AND a.workspace_id = p_workspace_id AND a.is_active
  FOR KEY SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active source account not found in workspace' USING ERRCODE = '42501';
  END IF;

  SELECT a.opening_at INTO v_destination_opening
  FROM public.financial_accounts AS a
  WHERE a.id = p_destination_account_id AND a.workspace_id = p_workspace_id
    AND a.currency_code = v_currency AND a.is_active
  FOR KEY SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active destination account must share workspace and currency' USING ERRCODE = '42501';
  END IF;
  IF v_transaction_date < v_source_opening OR v_transaction_date < v_destination_opening THEN
    RAISE EXCEPTION 'Transfer date precedes an account opening date' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, idempotency_key, source
  ) VALUES (
    p_workspace_id, v_user_id, 'transfer', p_amount_minor, v_currency,
    v_transaction_date, v_description, p_idempotency_key, 'web'
  ) RETURNING id INTO v_transaction_id;

  INSERT INTO public.account_entries (
    workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code
  ) VALUES
    (p_workspace_id, p_source_account_id, v_transaction_id, 'transfer', -p_amount_minor, v_currency),
    (p_workspace_id, p_destination_account_id, v_transaction_id, 'transfer', p_amount_minor, v_currency);

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, p_workspace_id, 'transfer.posted', 'transaction', v_transaction_id, 'web');

  RETURN v_transaction_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.reverse_transaction(
  p_workspace_id uuid,
  p_transaction_id uuid,
  p_reason text,
  p_idempotency_key text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_original public.transactions%ROWTYPE;
  v_existing public.transactions%ROWTYPE;
  v_reversal_id uuid;
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_transaction_id IS NULL OR p_reason IS NULL
     OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
     OR p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'A bounded reversal reason and idempotency key are required' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(p_workspace_id::text || ':web:' || p_idempotency_key, 0)
  );
  SELECT * INTO v_existing
  FROM public.transactions
  WHERE workspace_id = p_workspace_id AND source = 'web'
    AND idempotency_key = p_idempotency_key;
  IF FOUND THEN
    SELECT * INTO v_original
    FROM public.transactions
    WHERE id = p_transaction_id AND workspace_id = p_workspace_id;
    IF NOT FOUND OR v_existing.created_by IS DISTINCT FROM v_user_id
       OR v_existing.reversed_transaction_id IS DISTINCT FROM p_transaction_id
       OR v_existing.reversal_reason IS DISTINCT FROM p_reason
       OR v_existing.notes IS DISTINCT FROM p_reason
       OR v_existing.transaction_type IS DISTINCT FROM v_original.transaction_type
       OR v_existing.amount_minor IS DISTINCT FROM v_original.amount_minor
       OR v_existing.currency_code IS DISTINCT FROM v_original.currency_code
       OR v_existing.payment_method_id IS DISTINCT FROM v_original.payment_method_id
       OR v_existing.description IS DISTINCT FROM left('Reversal: ' || v_original.description, 500)
       OR NOT private.transaction_splits_match(
         v_existing.id,
         coalesce((
           SELECT jsonb_agg(jsonb_build_object(
             'category_id', s.category_id,
             'amount_minor', s.amount_minor,
             'description', s.description,
             'split_order', s.split_order
           ) ORDER BY s.split_order)
           FROM public.transaction_splits AS s
           WHERE s.transaction_id = v_original.id
         ), '[]'::jsonb)
       )
       OR (SELECT count(*) FROM public.account_entries WHERE transaction_id = v_existing.id)
         <> (SELECT count(*) FROM public.account_entries WHERE transaction_id = v_original.id)
       OR EXISTS (
         SELECT 1
         FROM public.account_entries AS original_entry
         WHERE original_entry.transaction_id = v_original.id
           AND NOT EXISTS (
             SELECT 1
             FROM public.account_entries AS reversal_entry
             WHERE reversal_entry.transaction_id = v_existing.id
               AND reversal_entry.reversal_of_entry_id = original_entry.id
               AND reversal_entry.account_id = original_entry.account_id
               AND reversal_entry.entry_type = 'reversal'
               AND reversal_entry.amount_minor = -original_entry.amount_minor
               AND reversal_entry.currency_code = original_entry.currency_code
           )
       ) THEN
      RAISE EXCEPTION 'Idempotency key already used for different reversal details'
        USING ERRCODE = '23505';
    END IF;
    RETURN v_existing.id;
  END IF;

  SELECT * INTO v_original
  FROM public.transactions AS t
  WHERE t.id = p_transaction_id AND t.workspace_id = p_workspace_id
  FOR UPDATE;
  IF NOT FOUND OR v_original.status <> 'posted' OR v_original.reversed_transaction_id IS NOT NULL THEN
    RAISE EXCEPTION 'Posted transaction not found or already reversed' USING ERRCODE = 'P0002';
  END IF;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, notes, status, idempotency_key, source,
    payment_method_id, reversed_transaction_id, reversal_reason
  ) VALUES (
    p_workspace_id, v_user_id, v_original.transaction_type, v_original.amount_minor,
    v_original.currency_code, now(), left('Reversal: ' || v_original.description, 500),
    p_reason, 'posted', p_idempotency_key, 'web', v_original.payment_method_id,
    v_original.id, p_reason
  ) RETURNING id INTO v_reversal_id;

  INSERT INTO public.transaction_splits (
    transaction_id, workspace_id, category_id, amount_minor, description, split_order
  )
  SELECT v_reversal_id, s.workspace_id, s.category_id, s.amount_minor, s.description, s.split_order
  FROM public.transaction_splits AS s
  WHERE s.transaction_id = v_original.id;

  INSERT INTO public.account_entries (
    workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code, reversal_of_entry_id
  )
  SELECT e.workspace_id, e.account_id, v_reversal_id, 'reversal', -e.amount_minor, e.currency_code, e.id
  FROM public.account_entries AS e
  WHERE e.transaction_id = v_original.id;

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, p_workspace_id, 'transaction.reversed', 'transaction', v_original.id, 'web');

  RETURN v_reversal_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.bot_post_income_expense(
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
  v_existing public.transactions%ROWTYPE;
  v_description text := btrim(coalesce(p_description, ''));
  v_transaction_date timestamptz;
BEGIN
  IF p_transaction_type IS NULL OR p_transaction_type NOT IN ('income', 'expense')
     OR p_amount IS NULL OR p_amount <= 0
     OR p_category_name IS NULL OR length(btrim(p_category_name)) NOT BETWEEN 1 AND 80
     OR length(v_description) > 500 OR p_transaction_date IS NULL
     OR p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Invalid transaction details' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, true);
  IF v_context.preferred_currency IS NULL OR v_context.workspace_timezone IS NULL THEN
    RAISE EXCEPTION 'Configure a preferred currency and workspace timezone first' USING ERRCODE = 'P0002';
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

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_context.workspace_id::text || ':' || p_idempotency_key, 0)
  );
  SELECT * INTO v_existing
  FROM public.transactions AS t
  WHERE t.workspace_id = v_context.workspace_id
    AND t.source = 'telegram' AND t.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_existing.created_by IS DISTINCT FROM v_context.user_id
       OR v_existing.transaction_type IS DISTINCT FROM p_transaction_type
       OR v_existing.amount_minor IS DISTINCT FROM v_amount_minor
       OR v_existing.currency_code IS DISTINCT FROM v_context.preferred_currency
       OR v_existing.description IS DISTINCT FROM v_description
       OR v_existing.transaction_date IS DISTINCT FROM v_transaction_date
       OR (SELECT count(*) FROM public.transaction_splits
           WHERE transaction_id = v_existing.id) <> 1
       OR NOT EXISTS (
         SELECT 1
         FROM public.transaction_splits AS s
         JOIN public.categories AS c
           ON c.id = s.category_id AND c.workspace_id = s.workspace_id
         WHERE s.transaction_id = v_existing.id
           AND s.workspace_id = v_context.workspace_id
           AND s.amount_minor = v_amount_minor
           AND s.description IS NOT DISTINCT FROM nullif(v_description, '')
           AND s.split_order = 1
           AND c.category_type = p_transaction_type
           AND lower(c.name) = lower(btrim(p_category_name))
       )
       OR (SELECT count(*) FROM public.account_entries
           WHERE transaction_id = v_existing.id) <> 1
       OR NOT EXISTS (
         SELECT 1
         FROM public.account_entries AS e
         WHERE e.transaction_id = v_existing.id
           AND e.workspace_id = v_context.workspace_id
           AND e.entry_type = p_transaction_type
           AND e.currency_code = v_context.preferred_currency
           AND e.amount_minor = CASE
             WHEN p_transaction_type = 'income' THEN v_amount_minor ELSE -v_amount_minor
           END
       ) THEN
      RAISE EXCEPTION 'Idempotency key was already used for different transaction details'
        USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'transaction_id', v_existing.id,
      'currency_code', v_existing.currency_code,
      'amount_minor', v_existing.amount_minor,
      'duplicate', true
    );
  END IF;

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

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, idempotency_key, source
  ) VALUES (
    v_context.workspace_id, v_context.user_id, p_transaction_type, v_amount_minor,
    v_context.preferred_currency, v_transaction_date, v_description, p_idempotency_key, 'telegram'
  ) RETURNING id INTO v_transaction_id;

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

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_context.workspace_id::text || ':' || p_idempotency_key::text, 0)
  );
  SELECT e.* INTO v_existing_event
  FROM public.debt_credit_events AS e
  WHERE e.workspace_id = v_context.workspace_id
    AND e.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    SELECT r.* INTO v_record
    FROM public.debt_credit_records AS r
    WHERE r.id = v_existing_event.obligation_id
      AND r.workspace_id = v_context.workspace_id;
    IF FOUND THEN
      v_minor_units := CASE
        WHEN v_record.currency_code IN (
          'BIF', 'CLP', 'DJF', 'GNF', 'ISK', 'JPY', 'KMF', 'KRW',
          'PYG', 'RWF', 'UGX', 'UYI', 'VND', 'VUV', 'XAF', 'XOF', 'XPF'
        ) THEN 0
        WHEN v_record.currency_code IN ('BHD', 'IQD', 'JOD', 'KWD', 'LYD', 'OMR', 'TND') THEN 3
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
    END IF;
    IF NOT FOUND
       OR v_existing_event.obligation_id IS DISTINCT FROM p_obligation_id
       OR v_existing_event.event_type IS DISTINCT FROM (
         CASE WHEN v_record.record_type = 'debt' THEN 'repayment' ELSE 'collection' END
       )
       OR v_existing_event.created_by IS DISTINCT FROM v_context.user_id
       OR v_existing_event.currency_code IS DISTINCT FROM v_record.currency_code
       OR v_existing_event.principal_minor IS DISTINCT FROM v_principal_minor
       OR v_existing_event.interest_minor IS DISTINCT FROM v_interest_minor
       OR v_existing_event.fees_minor IS DISTINCT FROM v_fees_minor
       OR v_existing_event.transaction_date IS DISTINCT FROM v_event_date THEN
      RAISE EXCEPTION 'Idempotency key already used for different settlement details'
        USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'event_id', v_existing_event.id,
      'id', v_record.id,
      'record_type', v_record.record_type,
      'person_name', v_record.person_name,
      'original_principal_minor', v_record.original_principal_minor,
      'principal_minor', v_existing_event.principal_minor,
      'interest_minor', v_existing_event.interest_minor,
      'fees_minor', v_existing_event.fees_minor,
      'balance_minor', v_existing_event.balance_after_minor,
      'currency_code', v_existing_event.currency_code,
      'status', v_existing_event.status_after,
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
  v_minor_units := CASE
    WHEN v_record.currency_code IN (
      'BIF', 'CLP', 'DJF', 'GNF', 'ISK', 'JPY', 'KMF', 'KRW',
      'PYG', 'RWF', 'UGX', 'UYI', 'VND', 'VUV', 'XAF', 'XOF', 'XPF'
    ) THEN 0
    WHEN v_record.currency_code IN ('BHD', 'IQD', 'JOD', 'KWD', 'LYD', 'OMR', 'TND') THEN 3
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

CREATE OR REPLACE FUNCTION public.web_settle_debt_credit(
  p_workspace_id uuid,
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
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_workspace_timezone text;
  v_record public.debt_credit_records%ROWTYPE;
  v_existing_event public.debt_credit_events%ROWTYPE;
  v_minor_units integer;
  v_principal_minor bigint;
  v_interest_minor bigint;
  v_fees_minor bigint;
  v_balance_after bigint;
  v_status_after text;
  v_event_at timestamptz;
  v_principal_transaction_id uuid;
  v_interest_transaction_id uuid;
  v_fee_transaction_id uuid;
  v_income_or_expense text;
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_obligation_id IS NULL OR p_principal_amount IS NULL OR p_principal_amount <= 0
     OR coalesce(p_interest_amount, 0) < 0 OR coalesce(p_fees_amount, 0) < 0
     OR p_event_date IS NULL OR p_idempotency_key IS NULL THEN
    RAISE EXCEPTION 'Invalid repayment or collection details' USING ERRCODE = '22023';
  END IF;
  SELECT w.timezone INTO v_workspace_timezone
  FROM public.workspaces AS w
  WHERE w.id = p_workspace_id AND w.archived_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Workspace not found' USING ERRCODE = '42501';
  END IF;
  v_workspace_timezone := coalesce(nullif(v_workspace_timezone, ''), 'UTC');
  v_event_at := p_event_date::timestamp AT TIME ZONE v_workspace_timezone;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(p_workspace_id::text || ':' || p_idempotency_key::text, 0)
  );
  SELECT e.* INTO v_existing_event
  FROM public.debt_credit_events AS e
  WHERE e.workspace_id = p_workspace_id
    AND e.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_existing_event.obligation_id IS DISTINCT FROM p_obligation_id THEN
      RAISE EXCEPTION 'Idempotency key already used for different settlement details'
        USING ERRCODE = '23505';
    END IF;
    SELECT r.* INTO v_record
    FROM public.debt_credit_records AS r
    WHERE r.id = v_existing_event.obligation_id
      AND r.workspace_id = p_workspace_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Idempotency key already used for different settlement details'
        USING ERRCODE = '23505';
    END IF;

    v_minor_units := CASE
      WHEN v_record.currency_code IN (
        'BIF','CLP','DJF','GNF','ISK','JPY','KMF','KRW','PYG','RWF','UGX','UYI','VND','VUV','XAF','XOF','XPF'
      ) THEN 0
      WHEN v_record.currency_code IN ('BHD','IQD','JOD','KWD','LYD','OMR','TND') THEN 3
      ELSE 2
    END;
    IF p_principal_amount <> trunc(p_principal_amount, v_minor_units)
       OR coalesce(p_interest_amount, 0) <> trunc(coalesce(p_interest_amount, 0), v_minor_units)
       OR coalesce(p_fees_amount, 0) <> trunc(coalesce(p_fees_amount, 0), v_minor_units)
       OR greatest(p_principal_amount, coalesce(p_interest_amount, 0), coalesce(p_fees_amount, 0))
          * power(10::numeric, v_minor_units) > 9000000000000000 THEN
      RAISE EXCEPTION 'Amount precision or ledger limit exceeded' USING ERRCODE = '22003';
    END IF;
    v_principal_minor := (p_principal_amount * power(10::numeric, v_minor_units))::bigint;
    v_interest_minor := (coalesce(p_interest_amount, 0) * power(10::numeric, v_minor_units))::bigint;
    v_fees_minor := (coalesce(p_fees_amount, 0) * power(10::numeric, v_minor_units))::bigint;

    IF v_existing_event.event_type IS DISTINCT FROM (
         CASE WHEN v_record.record_type = 'debt' THEN 'repayment' ELSE 'collection' END
       )
       OR v_existing_event.created_by IS DISTINCT FROM v_user_id
       OR v_existing_event.currency_code IS DISTINCT FROM v_record.currency_code
       OR v_existing_event.principal_minor IS DISTINCT FROM v_principal_minor
       OR v_existing_event.interest_minor IS DISTINCT FROM v_interest_minor
       OR v_existing_event.fees_minor IS DISTINCT FROM v_fees_minor
       OR v_existing_event.transaction_date IS DISTINCT FROM v_event_at THEN
      RAISE EXCEPTION 'Idempotency key already used for different settlement details'
        USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'event_id', v_existing_event.id,
      'id', v_record.id,
      'record_type', v_record.record_type,
      'person_name', v_record.person_name,
      'original_principal_minor', v_record.original_principal_minor,
      'principal_minor', v_existing_event.principal_minor,
      'interest_minor', v_existing_event.interest_minor,
      'fees_minor', v_existing_event.fees_minor,
      'balance_minor', v_existing_event.balance_after_minor,
      'currency_code', v_existing_event.currency_code,
      'status', v_existing_event.status_after,
      'duplicate', true
    );
  END IF;

  SELECT r.* INTO v_record
  FROM public.debt_credit_records AS r
  WHERE r.id = p_obligation_id AND r.workspace_id = p_workspace_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Debt or credit record not found' USING ERRCODE = '42501';
  END IF;
  IF p_event_date < v_record.opened_on
     OR p_event_date > (now() AT TIME ZONE v_workspace_timezone)::date
     OR v_record.status = 'settled' THEN
    RAISE EXCEPTION 'Settlement date or record status is invalid' USING ERRCODE = '22023';
  END IF;

  v_minor_units := CASE
    WHEN v_record.currency_code IN (
      'BIF','CLP','DJF','GNF','ISK','JPY','KMF','KRW','PYG','RWF','UGX','UYI','VND','VUV','XAF','XOF','XPF'
    ) THEN 0
    WHEN v_record.currency_code IN ('BHD','IQD','JOD','KWD','LYD','OMR','TND') THEN 3
    ELSE 2
  END;
  IF p_principal_amount <> trunc(p_principal_amount, v_minor_units)
     OR coalesce(p_interest_amount, 0) <> trunc(coalesce(p_interest_amount, 0), v_minor_units)
     OR coalesce(p_fees_amount, 0) <> trunc(coalesce(p_fees_amount, 0), v_minor_units)
     OR greatest(p_principal_amount, coalesce(p_interest_amount, 0), coalesce(p_fees_amount, 0))
        * power(10::numeric, v_minor_units) > 9000000000000000 THEN
    RAISE EXCEPTION 'Amount precision or ledger limit exceeded' USING ERRCODE = '22003';
  END IF;
  v_principal_minor := (p_principal_amount * power(10::numeric, v_minor_units))::bigint;
  v_interest_minor := (coalesce(p_interest_amount, 0) * power(10::numeric, v_minor_units))::bigint;
  v_fees_minor := (coalesce(p_fees_amount, 0) * power(10::numeric, v_minor_units))::bigint;
  IF v_principal_minor > v_record.outstanding_minor THEN
    RAISE EXCEPTION 'Principal settlement exceeds outstanding balance' USING ERRCODE = '22023';
  END IF;

  v_balance_after := v_record.outstanding_minor - v_principal_minor;
  v_status_after := CASE WHEN v_balance_after = 0 THEN 'settled'
    WHEN v_balance_after = v_record.original_principal_minor THEN 'outstanding'
    ELSE 'partially_settled' END;
  v_income_or_expense := CASE WHEN v_record.record_type = 'debt' THEN 'expense' ELSE 'income' END;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, idempotency_key, source
  ) VALUES (
    p_workspace_id, v_user_id, 'transfer', v_principal_minor, v_record.currency_code,
    v_event_at, CASE WHEN v_record.record_type = 'debt' THEN 'Repayment to ' ELSE 'Collection from ' END || v_record.person_name,
    'web-ob:' || p_idempotency_key::text || ':principal', 'web'
  ) RETURNING id INTO v_principal_transaction_id;
  INSERT INTO public.account_entries (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
  VALUES
    (p_workspace_id, v_record.cash_account_id, v_principal_transaction_id, 'transfer',
      CASE WHEN v_record.record_type = 'debt' THEN -v_principal_minor ELSE v_principal_minor END, v_record.currency_code),
    (p_workspace_id, v_record.counterparty_account_id, v_principal_transaction_id, 'transfer',
      CASE WHEN v_record.record_type = 'debt' THEN v_principal_minor ELSE -v_principal_minor END, v_record.currency_code);

  IF v_interest_minor > 0 THEN
    INSERT INTO public.transactions (
      workspace_id, created_by, transaction_type, amount_minor, currency_code,
      transaction_date, description, idempotency_key, source
    ) VALUES (
      p_workspace_id, v_user_id, v_income_or_expense, v_interest_minor, v_record.currency_code,
      v_event_at, CASE WHEN v_record.record_type = 'debt' THEN 'Interest paid to ' ELSE 'Interest received from ' END || v_record.person_name,
      'web-ob:' || p_idempotency_key::text || ':interest', 'web'
    ) RETURNING id INTO v_interest_transaction_id;
    INSERT INTO public.account_entries (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
    VALUES (p_workspace_id, v_record.cash_account_id, v_interest_transaction_id, v_income_or_expense,
      CASE WHEN v_income_or_expense = 'income' THEN v_interest_minor ELSE -v_interest_minor END, v_record.currency_code);
  END IF;

  IF v_fees_minor > 0 THEN
    INSERT INTO public.transactions (
      workspace_id, created_by, transaction_type, amount_minor, currency_code,
      transaction_date, description, idempotency_key, source
    ) VALUES (
      p_workspace_id, v_user_id, v_income_or_expense, v_fees_minor, v_record.currency_code,
      v_event_at, CASE WHEN v_record.record_type = 'debt' THEN 'Fee paid to ' ELSE 'Fee received from ' END || v_record.person_name,
      'web-ob:' || p_idempotency_key::text || ':fees', 'web'
    ) RETURNING id INTO v_fee_transaction_id;
    INSERT INTO public.account_entries (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
    VALUES (p_workspace_id, v_record.cash_account_id, v_fee_transaction_id, v_income_or_expense,
      CASE WHEN v_income_or_expense = 'income' THEN v_fees_minor ELSE -v_fees_minor END, v_record.currency_code);
  END IF;

  UPDATE public.debt_credit_records SET outstanding_minor = v_balance_after, status = v_status_after
  WHERE id = p_obligation_id AND workspace_id = p_workspace_id;
  INSERT INTO public.debt_credit_events (
    workspace_id, obligation_id, currency_code, event_type, principal_minor,
    interest_minor, fees_minor, balance_after_minor, status_after, transaction_date,
    idempotency_key, description, principal_transaction_id, interest_transaction_id,
    fee_transaction_id, created_by
  ) VALUES (
    p_workspace_id, p_obligation_id, v_record.currency_code,
    CASE WHEN v_record.record_type = 'debt' THEN 'repayment' ELSE 'collection' END,
    v_principal_minor, v_interest_minor, v_fees_minor, v_balance_after, v_status_after,
    v_event_at, p_idempotency_key, '', v_principal_transaction_id,
    v_interest_transaction_id, v_fee_transaction_id, v_user_id
  );
  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source, metadata)
  VALUES (v_user_id, p_workspace_id, 'debt_credit.settled', 'debt_credit', p_obligation_id, 'web',
    jsonb_build_object('record_type', v_record.record_type, 'principal_minor', v_principal_minor,
      'interest_minor', v_interest_minor, 'fees_minor', v_fees_minor, 'balance_after_minor', v_balance_after));

  RETURN jsonb_build_object('id', p_obligation_id, 'record_type', v_record.record_type,
    'person_name', v_record.person_name, 'original_principal_minor', v_record.original_principal_minor,
    'principal_minor', v_principal_minor, 'interest_minor', v_interest_minor, 'fees_minor', v_fees_minor,
    'balance_minor', v_balance_after, 'currency_code', v_record.currency_code,
    'status', v_status_after, 'duplicate', false);
END;
$$;

CREATE OR REPLACE FUNCTION public.correct_income_expense(
  p_workspace_id uuid,
  p_original_transaction_id uuid,
  p_account_id uuid,
  p_transaction_type text,
  p_amount_minor bigint,
  p_currency_code text,
  p_transaction_date timestamptz,
  p_description text,
  p_idempotency_key text,
  p_splits jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_original public.transactions%ROWTYPE;
  v_reversal public.transactions%ROWTYPE;
  v_replacement public.transactions%ROWTYPE;
  v_reversal_id uuid;
  v_replacement_id uuid;
  v_splits jsonb := coalesce(p_splits, '[]'::jsonb);
  v_description text := coalesce(p_description, '');
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_original_transaction_id IS NULL OR p_account_id IS NULL
     OR p_transaction_type IS NULL OR p_transaction_type NOT IN ('income', 'expense')
     OR p_amount_minor IS NULL OR p_amount_minor < 1 OR p_amount_minor > 9000000000000000
     OR p_currency_code IS NULL OR p_currency_code !~ '^[A-Z]{3}$'
     OR p_transaction_date IS NULL OR p_idempotency_key IS NULL
     OR length(p_idempotency_key) NOT BETWEEN 1 AND 150
     OR jsonb_typeof(v_splits) <> 'array' OR jsonb_array_length(v_splits) > 100 THEN
    RAISE EXCEPTION 'Invalid transaction correction' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(p_workspace_id::text || ':web:' || p_idempotency_key, 0)
  );
  SELECT * INTO v_replacement
  FROM public.transactions
  WHERE workspace_id = p_workspace_id AND source = 'web'
    AND idempotency_key = 'edit:' || p_idempotency_key || ':replacement';
  IF FOUND THEN
    SELECT * INTO v_original
    FROM public.transactions
    WHERE id = p_original_transaction_id AND workspace_id = p_workspace_id;
    SELECT * INTO v_reversal
    FROM public.transactions
    WHERE workspace_id = p_workspace_id AND source = 'web'
      AND idempotency_key = 'edit:' || p_idempotency_key || ':reversal';

    IF NOT FOUND OR v_original.status IS DISTINCT FROM 'reversed'
       OR v_replacement.created_by IS DISTINCT FROM v_user_id
       OR v_replacement.transaction_type IS DISTINCT FROM p_transaction_type
       OR v_replacement.amount_minor IS DISTINCT FROM p_amount_minor
       OR v_replacement.currency_code IS DISTINCT FROM p_currency_code
       OR v_replacement.transaction_date IS DISTINCT FROM p_transaction_date
       OR v_replacement.description IS DISTINCT FROM v_description
       OR v_replacement.notes IS NOT NULL
       OR v_replacement.payment_method_id IS NOT NULL
       OR v_reversal.id IS NULL
       OR v_reversal.created_by IS DISTINCT FROM v_user_id
       OR v_reversal.reversed_transaction_id IS DISTINCT FROM p_original_transaction_id
       OR v_reversal.reversal_reason IS DISTINCT FROM 'Corrected from webapp'
       OR v_reversal.notes IS DISTINCT FROM 'Corrected from webapp'
       OR v_reversal.transaction_type IS DISTINCT FROM v_original.transaction_type
       OR v_reversal.amount_minor IS DISTINCT FROM v_original.amount_minor
       OR v_reversal.currency_code IS DISTINCT FROM v_original.currency_code
       OR v_reversal.payment_method_id IS DISTINCT FROM v_original.payment_method_id
       OR v_reversal.description IS DISTINCT FROM left('Reversal: ' || v_original.description, 500)
       OR (SELECT count(*) FROM public.account_entries
           WHERE transaction_id = v_replacement.id) <> 1
       OR NOT EXISTS (
         SELECT 1 FROM public.account_entries AS e
         WHERE e.transaction_id = v_replacement.id
           AND e.workspace_id = p_workspace_id AND e.account_id = p_account_id
           AND e.entry_type = p_transaction_type AND e.currency_code = p_currency_code
           AND e.amount_minor = CASE
             WHEN p_transaction_type = 'income' THEN p_amount_minor ELSE -p_amount_minor
           END
       )
       OR NOT private.transaction_splits_match(v_replacement.id, v_splits)
       OR NOT private.transaction_splits_match(
         v_reversal.id,
         coalesce((
           SELECT jsonb_agg(jsonb_build_object(
             'category_id', s.category_id,
             'amount_minor', s.amount_minor,
             'description', s.description,
             'split_order', s.split_order
           ) ORDER BY s.split_order)
           FROM public.transaction_splits AS s
           WHERE s.transaction_id = v_original.id
         ), '[]'::jsonb)
       )
       OR (SELECT count(*) FROM public.account_entries WHERE transaction_id = v_reversal.id)
         <> (SELECT count(*) FROM public.account_entries WHERE transaction_id = v_original.id)
       OR EXISTS (
         SELECT 1
         FROM public.account_entries AS original_entry
         WHERE original_entry.transaction_id = v_original.id
           AND NOT EXISTS (
             SELECT 1
             FROM public.account_entries AS reversal_entry
             WHERE reversal_entry.transaction_id = v_reversal.id
               AND reversal_entry.reversal_of_entry_id = original_entry.id
               AND reversal_entry.account_id = original_entry.account_id
               AND reversal_entry.entry_type = 'reversal'
               AND reversal_entry.amount_minor = -original_entry.amount_minor
               AND reversal_entry.currency_code = original_entry.currency_code
           )
       ) THEN
      RAISE EXCEPTION 'Idempotency key already used for different correction details'
        USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'reversal_id', v_reversal.id,
      'transaction_id', v_replacement.id,
      'duplicate', true
    );
  END IF;

  SELECT * INTO v_original FROM public.transactions
  WHERE id = p_original_transaction_id AND workspace_id = p_workspace_id FOR UPDATE;
  IF NOT FOUND OR v_original.transaction_type NOT IN ('income', 'expense') THEN
    RAISE EXCEPTION 'Income or expense transaction not found' USING ERRCODE = 'P0002';
  END IF;
  IF v_original.status <> 'posted' OR v_original.reversed_transaction_id IS NOT NULL THEN
    RAISE EXCEPTION 'Transaction is no longer editable' USING ERRCODE = 'P0002';
  END IF;

  v_reversal_id := public.reverse_transaction(
    p_workspace_id, p_original_transaction_id, 'Corrected from webapp',
    'edit:' || p_idempotency_key || ':reversal'
  );
  v_replacement_id := public.post_income_expense(
    p_workspace_id, p_account_id, p_transaction_type, p_amount_minor, p_currency_code,
    p_transaction_date, v_description, NULL,
    'edit:' || p_idempotency_key || ':replacement', v_splits, NULL
  );
  RETURN jsonb_build_object('reversal_id', v_reversal_id, 'transaction_id', v_replacement_id, 'duplicate', false);
END;
$$;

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
  v_opening_event_id uuid;
  v_existing_source text;
  v_existing_user_id uuid;
  v_existing_request jsonb;
  v_existing_obligation_id uuid;
  v_existing_event_id uuid;
  v_request jsonb;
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
  v_request := jsonb_build_object(
    'record_type', p_record_type,
    'person_name', v_person_name,
    'principal_minor', v_principal_minor,
    'currency_code', v_context.preferred_currency,
    'description', v_description,
    'opened_on', p_opened_on,
    'due_on', p_due_on
  );

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_context.workspace_id::text || ':' || p_idempotency_key::text, 0)
  );
  SELECT operation_source, created_by, request_payload, obligation_id, opening_event_id
    INTO v_existing_source, v_existing_user_id, v_existing_request,
         v_existing_obligation_id, v_existing_event_id
  FROM private.debt_credit_creation_idempotency
  WHERE workspace_id = v_context.workspace_id AND idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_existing_source IS DISTINCT FROM 'telegram'
       OR v_existing_user_id IS DISTINCT FROM v_context.user_id
       OR v_existing_request IS DISTINCT FROM v_request THEN
      RAISE EXCEPTION 'Idempotency key already used for different debt or credit details'
        USING ERRCODE = '23505';
    END IF;
    SELECT e.* INTO v_existing_event
    FROM public.debt_credit_events AS e
    WHERE e.id = v_existing_event_id AND e.workspace_id = v_context.workspace_id
      AND e.obligation_id = v_existing_obligation_id AND e.event_type = 'opened';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Idempotency record is unavailable' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'id', v_existing_obligation_id,
      'record_type', v_existing_request->>'record_type',
      'person_name', v_existing_request->>'person_name',
      'original_principal_minor', (v_existing_request->>'principal_minor')::bigint,
      'balance_minor', v_existing_event.balance_after_minor,
      'currency_code', v_existing_request->>'currency_code',
      'opened_on', (v_existing_request->>'opened_on')::date,
      'due_on', (v_existing_request->>'due_on')::date,
      'status', v_existing_event.status_after,
      'duplicate', true
    );
  END IF;

  SELECT e.* INTO v_existing_event
  FROM public.debt_credit_events AS e
  WHERE e.workspace_id = v_context.workspace_id AND e.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    RAISE EXCEPTION 'Idempotency key is already associated with a prior financial operation'
      USING ERRCODE = '23505';
  END IF;

  SELECT count(*), (array_agg(a.id ORDER BY a.created_at))[1],
         (array_agg(a.opening_at ORDER BY a.created_at))[1]
    INTO v_cash_account_count, v_cash_account_id, v_cash_account_opening_at
  FROM public.financial_accounts AS a
  WHERE a.workspace_id = v_context.workspace_id
    AND a.currency_code = v_context.preferred_currency AND a.is_active;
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
    v_context.preferred_currency, v_transaction_date, false,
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
  ) RETURNING id INTO v_opening_event_id;

  INSERT INTO private.debt_credit_creation_idempotency (
    workspace_id, idempotency_key, operation_source, created_by, request_payload,
    obligation_id, opening_event_id
  ) VALUES (
    v_context.workspace_id, p_idempotency_key, 'telegram', v_context.user_id,
    v_request, v_obligation_id, v_opening_event_id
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

CREATE OR REPLACE FUNCTION public.web_create_debt_credit(
  p_workspace_id uuid,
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
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_currency text;
  v_timezone text;
  v_person_name text := btrim(coalesce(p_person_name, ''));
  v_description text := btrim(coalesce(p_description, ''));
  v_minor_units integer;
  v_principal_minor bigint;
  v_cash_account_id uuid;
  v_cash_opening_at timestamptz;
  v_account_count integer;
  v_counterparty_account_id uuid;
  v_obligation_id uuid;
  v_transaction_id uuid;
  v_transaction_date timestamptz;
  v_existing_event public.debt_credit_events%ROWTYPE;
  v_opening_event_id uuid;
  v_existing_source text;
  v_existing_user_id uuid;
  v_existing_request jsonb;
  v_existing_obligation_id uuid;
  v_existing_event_id uuid;
  v_request jsonb;
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_record_type IS NULL OR p_record_type NOT IN ('debt', 'credit')
     OR length(v_person_name) NOT BETWEEN 1 AND 120 OR p_amount IS NULL OR p_amount <= 0
     OR length(v_description) > 500 OR p_opened_on IS NULL
     OR (p_due_on IS NOT NULL AND p_due_on < p_opened_on) OR p_idempotency_key IS NULL THEN
    RAISE EXCEPTION 'Invalid debt or credit details' USING ERRCODE = '22023';
  END IF;

  SELECT w.timezone, us.preferred_currency INTO v_timezone, v_currency
  FROM public.workspaces AS w
  JOIN public.workspace_members AS wm ON wm.workspace_id = w.id
    AND wm.user_id = v_user_id AND wm.status = 'active'
  LEFT JOIN public.user_settings AS us ON us.user_id = v_user_id
  WHERE w.id = p_workspace_id AND w.archived_at IS NULL;
  IF v_currency IS NULL OR v_timezone IS NULL THEN
    RAISE EXCEPTION 'Configure a preferred currency and workspace timezone first' USING ERRCODE = 'P0002';
  END IF;
  IF p_opened_on > (now() AT TIME ZONE v_timezone)::date THEN
    RAISE EXCEPTION 'Opening date cannot be in the future' USING ERRCODE = '22023';
  END IF;

  v_transaction_date := p_opened_on::timestamp AT TIME ZONE v_timezone;
  v_minor_units := CASE
    WHEN v_currency IN (
      'BIF','CLP','DJF','GNF','ISK','JPY','KMF','KRW','PYG','RWF','UGX','UYI','VND','VUV','XAF','XOF','XPF'
    ) THEN 0
    WHEN v_currency IN ('BHD','IQD','JOD','KWD','LYD','OMR','TND') THEN 3
    ELSE 2
  END;
  IF p_amount <> trunc(p_amount, v_minor_units)
     OR p_amount * power(10::numeric, v_minor_units) > 9000000000000000 THEN
    RAISE EXCEPTION 'Amount has unsupported precision or exceeds the ledger limit' USING ERRCODE = '22003';
  END IF;
  v_principal_minor := (p_amount * power(10::numeric, v_minor_units))::bigint;
  v_request := jsonb_build_object(
    'record_type', p_record_type,
    'person_name', v_person_name,
    'principal_minor', v_principal_minor,
    'currency_code', v_currency,
    'description', v_description,
    'opened_on', p_opened_on,
    'due_on', p_due_on
  );

  PERFORM pg_advisory_xact_lock(
    hashtextextended(p_workspace_id::text || ':' || p_idempotency_key::text, 0)
  );
  SELECT operation_source, created_by, request_payload, obligation_id, opening_event_id
    INTO v_existing_source, v_existing_user_id, v_existing_request,
         v_existing_obligation_id, v_existing_event_id
  FROM private.debt_credit_creation_idempotency
  WHERE workspace_id = p_workspace_id AND idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_existing_source IS DISTINCT FROM 'web'
       OR v_existing_user_id IS DISTINCT FROM v_user_id
       OR v_existing_request IS DISTINCT FROM v_request THEN
      RAISE EXCEPTION 'Idempotency key already used for different debt or credit details'
        USING ERRCODE = '23505';
    END IF;
    SELECT e.* INTO v_existing_event
    FROM public.debt_credit_events AS e
    WHERE e.id = v_existing_event_id AND e.workspace_id = p_workspace_id
      AND e.obligation_id = v_existing_obligation_id AND e.event_type = 'opened';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Idempotency record is unavailable' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object(
      'id', v_existing_obligation_id,
      'record_type', v_existing_request->>'record_type',
      'person_name', v_existing_request->>'person_name',
      'original_principal_minor', (v_existing_request->>'principal_minor')::bigint,
      'balance_minor', v_existing_event.balance_after_minor,
      'currency_code', v_existing_request->>'currency_code',
      'opened_on', (v_existing_request->>'opened_on')::date,
      'due_on', (v_existing_request->>'due_on')::date,
      'status', v_existing_event.status_after,
      'duplicate', true
    );
  END IF;

  SELECT e.* INTO v_existing_event
  FROM public.debt_credit_events AS e
  WHERE e.workspace_id = p_workspace_id AND e.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    RAISE EXCEPTION 'Idempotency key is already associated with a prior financial operation'
      USING ERRCODE = '23505';
  END IF;

  SELECT count(*), (array_agg(a.id ORDER BY a.created_at))[1],
         (array_agg(a.opening_at ORDER BY a.created_at))[1]
  INTO v_account_count, v_cash_account_id, v_cash_opening_at
  FROM public.financial_accounts AS a
  WHERE a.workspace_id = p_workspace_id AND a.currency_code = v_currency AND a.is_active;
  IF v_account_count <> 1 THEN
    RAISE EXCEPTION 'Exactly one active account in the preferred currency is required' USING ERRCODE = 'P0002';
  END IF;
  IF v_transaction_date < v_cash_opening_at THEN
    RAISE EXCEPTION 'Opening date precedes the active account opening date' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.financial_accounts (
    workspace_id, name, account_type, account_class, currency_code, opening_at, is_active, description
  ) VALUES (
    p_workspace_id,
    left(CASE WHEN p_record_type = 'debt' THEN 'Debt payable: ' ELSE 'Receivable: ' END || v_person_name, 100),
    CASE WHEN p_record_type = 'debt' THEN 'liability' ELSE 'other_asset' END,
    CASE WHEN p_record_type = 'debt' THEN 'liability' ELSE 'asset' END,
    v_currency, v_transaction_date, false,
    'Web-managed debt/credit counterparty ledger account'
  ) RETURNING id INTO v_counterparty_account_id;

  INSERT INTO public.debt_credit_records (
    workspace_id, created_by, record_type, person_name, original_principal_minor,
    outstanding_minor, currency_code, description, opened_on, due_on, status,
    cash_account_id, counterparty_account_id
  ) VALUES (
    p_workspace_id, v_user_id, p_record_type, v_person_name, v_principal_minor,
    v_principal_minor, v_currency, v_description, p_opened_on, p_due_on,
    'outstanding', v_cash_account_id, v_counterparty_account_id
  ) RETURNING id INTO v_obligation_id;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, idempotency_key, source
  ) VALUES (
    p_workspace_id, v_user_id, 'transfer', v_principal_minor, v_currency,
    v_transaction_date,
    CASE WHEN p_record_type = 'debt' THEN 'Borrowed from ' ELSE 'Lent to ' END || v_person_name,
    'web-ob:' || p_idempotency_key::text || ':principal', 'web'
  ) RETURNING id INTO v_transaction_id;

  INSERT INTO public.account_entries (
    workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code
  ) VALUES
    (p_workspace_id, v_cash_account_id, v_transaction_id, 'transfer',
      CASE WHEN p_record_type = 'debt' THEN v_principal_minor ELSE -v_principal_minor END, v_currency),
    (p_workspace_id, v_counterparty_account_id, v_transaction_id, 'transfer',
      CASE WHEN p_record_type = 'debt' THEN -v_principal_minor ELSE v_principal_minor END, v_currency);

  INSERT INTO public.debt_credit_events (
    workspace_id, obligation_id, currency_code, event_type, principal_minor,
    balance_after_minor, status_after, transaction_date, idempotency_key,
    description, principal_transaction_id, created_by
  ) VALUES (
    p_workspace_id, v_obligation_id, v_currency, 'opened', v_principal_minor,
    v_principal_minor, 'outstanding', v_transaction_date, p_idempotency_key,
    v_description, v_transaction_id, v_user_id
  ) RETURNING id INTO v_opening_event_id;

  INSERT INTO private.debt_credit_creation_idempotency (
    workspace_id, idempotency_key, operation_source, created_by, request_payload,
    obligation_id, opening_event_id
  ) VALUES (
    p_workspace_id, p_idempotency_key, 'web', v_user_id, v_request,
    v_obligation_id, v_opening_event_id
  );

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source, metadata)
  VALUES (v_user_id, p_workspace_id, 'debt_credit.opened', 'debt_credit', v_obligation_id, 'web',
    jsonb_build_object('record_type', p_record_type, 'principal_minor', v_principal_minor));

  RETURN jsonb_build_object(
    'id', v_obligation_id,
    'record_type', p_record_type,
    'person_name', v_person_name,
    'original_principal_minor', v_principal_minor,
    'balance_minor', v_principal_minor,
    'currency_code', v_currency,
    'opened_on', p_opened_on,
    'due_on', p_due_on,
    'status', 'outstanding',
    'duplicate', false
  );
END;
$$;
