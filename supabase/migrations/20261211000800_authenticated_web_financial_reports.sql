CREATE OR REPLACE FUNCTION private.calculate_workspace_financial_report(
  p_workspace_id uuid,
  p_preferred_currency text,
  p_timezone text,
  p_period text,
  p_from_date date,
  p_through_date date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
DECLARE
  v_timezone text := coalesce(nullif(p_timezone, ''), 'UTC');
  v_from_at timestamptz;
  v_to_exclusive timestamptz;
  v_currency_code text;
  v_currencies jsonb := '[]'::jsonb;
  v_currency_has_activity boolean;
  v_report_has_activity boolean := false;
  v_income_minor numeric;
  v_expense_minor numeric;
  v_income_count bigint;
  v_expense_count bigint;
  v_net_cash_flow_minor numeric;
  v_income_categories jsonb;
  v_expense_categories jsonb;
  v_highest_expense jsonb;
  v_outstanding_debt_minor numeric;
  v_outstanding_credit_minor numeric;
  v_borrowed_principal_minor numeric;
  v_repaid_principal_minor numeric;
  v_lent_principal_minor numeric;
  v_collected_principal_minor numeric;
  v_event_count bigint;
BEGIN
  IF p_workspace_id IS NULL OR p_from_date IS NULL OR p_through_date IS NULL
     OR p_from_date > p_through_date THEN
    RAISE EXCEPTION 'Invalid workspace report range' USING ERRCODE = '22023';
  END IF;
  v_from_at := p_from_date::timestamp AT TIME ZONE v_timezone;
  v_to_exclusive := (p_through_date + 1)::timestamp AT TIME ZONE v_timezone;

  FOR v_currency_code IN
    SELECT currency_code
    FROM (
      SELECT t.currency_code
      FROM public.transactions AS t
      WHERE t.workspace_id = p_workspace_id AND t.status = 'posted'
        AND t.transaction_type IN ('income', 'expense')
        AND t.transaction_date >= v_from_at AND t.transaction_date < v_to_exclusive
      UNION
      SELECT r.currency_code FROM public.debt_credit_records AS r
      WHERE r.workspace_id = p_workspace_id AND r.outstanding_minor > 0
      UNION
      SELECT e.currency_code FROM public.debt_credit_events AS e
      WHERE e.workspace_id = p_workspace_id
        AND e.transaction_date >= v_from_at AND e.transaction_date < v_to_exclusive
      UNION
      SELECT p_preferred_currency WHERE p_preferred_currency IS NOT NULL
    ) AS report_currencies
    ORDER BY currency_code
  LOOP
    SELECT
      coalesce(sum(t.amount_minor) FILTER (WHERE t.transaction_type = 'income'), 0),
      coalesce(sum(t.amount_minor) FILTER (WHERE t.transaction_type = 'expense'), 0),
      count(*) FILTER (WHERE t.transaction_type = 'income'),
      count(*) FILTER (WHERE t.transaction_type = 'expense')
    INTO v_income_minor, v_expense_minor, v_income_count, v_expense_count
    FROM public.transactions AS t
    WHERE t.workspace_id = p_workspace_id AND t.currency_code = v_currency_code
      AND t.status = 'posted' AND t.transaction_type IN ('income', 'expense')
      AND t.transaction_date >= v_from_at AND t.transaction_date < v_to_exclusive;

    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'category', category_totals.category_name,
      'amount_minor', category_totals.amount_minor::text,
      'percentage', CASE WHEN v_income_minor = 0 THEN 0::numeric
        ELSE round(category_totals.amount_minor * 100 / v_income_minor, 1) END
    ) ORDER BY category_totals.amount_minor DESC, category_totals.category_name), '[]'::jsonb)
    INTO v_income_categories
    FROM (
      SELECT coalesce(c.name, 'Uncategorized') AS category_name,
        sum(CASE WHEN s.id IS NULL THEN t.amount_minor::numeric ELSE s.amount_minor::numeric END) AS amount_minor
      FROM public.transactions AS t
      LEFT JOIN public.transaction_splits AS s
        ON s.transaction_id = t.id AND s.workspace_id = t.workspace_id
      LEFT JOIN public.categories AS c
        ON c.id = s.category_id AND c.workspace_id = s.workspace_id
      WHERE t.workspace_id = p_workspace_id AND t.currency_code = v_currency_code
        AND t.status = 'posted' AND t.transaction_type = 'income'
        AND t.transaction_date >= v_from_at AND t.transaction_date < v_to_exclusive
      GROUP BY coalesce(c.name, 'Uncategorized')
    ) AS category_totals;

    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'category', category_totals.category_name,
      'amount_minor', category_totals.amount_minor::text,
      'percentage', CASE WHEN v_expense_minor = 0 THEN 0::numeric
        ELSE round(category_totals.amount_minor * 100 / v_expense_minor, 1) END
    ) ORDER BY category_totals.amount_minor DESC, category_totals.category_name), '[]'::jsonb)
    INTO v_expense_categories
    FROM (
      SELECT coalesce(c.name, 'Uncategorized') AS category_name,
        sum(CASE WHEN s.id IS NULL THEN t.amount_minor::numeric ELSE s.amount_minor::numeric END) AS amount_minor
      FROM public.transactions AS t
      LEFT JOIN public.transaction_splits AS s
        ON s.transaction_id = t.id AND s.workspace_id = t.workspace_id
      LEFT JOIN public.categories AS c
        ON c.id = s.category_id AND c.workspace_id = s.workspace_id
      WHERE t.workspace_id = p_workspace_id AND t.currency_code = v_currency_code
        AND t.status = 'posted' AND t.transaction_type = 'expense'
        AND t.transaction_date >= v_from_at AND t.transaction_date < v_to_exclusive
      GROUP BY coalesce(c.name, 'Uncategorized')
    ) AS category_totals;

    SELECT jsonb_build_object(
      'amount_minor', t.amount_minor,
      'description', t.description,
      'transaction_date', t.transaction_date
    ) INTO v_highest_expense
    FROM public.transactions AS t
    WHERE t.workspace_id = p_workspace_id AND t.currency_code = v_currency_code
      AND t.status = 'posted' AND t.transaction_type = 'expense'
      AND t.transaction_date >= v_from_at AND t.transaction_date < v_to_exclusive
    ORDER BY t.amount_minor DESC, t.transaction_date DESC, t.id DESC
    LIMIT 1;

    SELECT
      coalesce(sum(r.outstanding_minor) FILTER (WHERE r.record_type = 'debt'), 0),
      coalesce(sum(r.outstanding_minor) FILTER (WHERE r.record_type = 'credit'), 0)
    INTO v_outstanding_debt_minor, v_outstanding_credit_minor
    FROM public.debt_credit_records AS r
    WHERE r.workspace_id = p_workspace_id AND r.currency_code = v_currency_code;

    SELECT
      coalesce(sum(e.principal_minor) FILTER (WHERE r.record_type = 'debt' AND e.event_type = 'opened'), 0),
      coalesce(sum(e.principal_minor) FILTER (WHERE r.record_type = 'debt' AND e.event_type = 'repayment'), 0),
      coalesce(sum(e.principal_minor) FILTER (WHERE r.record_type = 'credit' AND e.event_type = 'opened'), 0),
      coalesce(sum(e.principal_minor) FILTER (WHERE r.record_type = 'credit' AND e.event_type = 'collection'), 0),
      count(*)
    INTO v_borrowed_principal_minor, v_repaid_principal_minor,
         v_lent_principal_minor, v_collected_principal_minor, v_event_count
    FROM public.debt_credit_events AS e
    JOIN public.debt_credit_records AS r
      ON r.id = e.obligation_id AND r.workspace_id = e.workspace_id
    WHERE e.workspace_id = p_workspace_id AND e.currency_code = v_currency_code
      AND e.transaction_date >= v_from_at AND e.transaction_date < v_to_exclusive;

    v_net_cash_flow_minor := v_income_minor - v_expense_minor;
    v_currency_has_activity := v_income_count + v_expense_count + v_event_count > 0;
    v_report_has_activity := v_report_has_activity OR v_currency_has_activity;
    v_currencies := v_currencies || jsonb_build_array(jsonb_build_object(
      'currency_code', v_currency_code,
      'income_minor', v_income_minor::text,
      'income_count', v_income_count,
      'income_categories', v_income_categories,
      'expense_minor', v_expense_minor::text,
      'expense_count', v_expense_count,
      'expense_categories', v_expense_categories,
      'net_cash_flow_minor', v_net_cash_flow_minor::text,
      'highest_expense', v_highest_expense,
      'outstanding_debt_minor', v_outstanding_debt_minor::text,
      'outstanding_credit_minor', v_outstanding_credit_minor::text,
      'borrowed_principal_minor', v_borrowed_principal_minor::text,
      'repaid_principal_minor', v_repaid_principal_minor::text,
      'lent_principal_minor', v_lent_principal_minor::text,
      'collected_principal_minor', v_collected_principal_minor::text,
      'has_activity', v_currency_has_activity
    ));
  END LOOP;

  RETURN jsonb_build_object(
    'period', p_period,
    'timezone', v_timezone,
    'from_date', p_from_date,
    'through_date', p_through_date,
    'from', v_from_at,
    'to_exclusive', v_to_exclusive,
    'has_activity', v_report_has_activity,
    'currencies', v_currencies
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_workspace_financial_report(
  p_period text,
  p_from_date date DEFAULT NULL,
  p_through_date date DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_workspace_id uuid;
  v_workspace_count integer;
  v_timezone text;
  v_preferred_currency text;
  v_from_date date;
  v_through_date date;
  v_from_at timestamptz;
  v_to_exclusive timestamptz;
  v_currency_code text;
  v_currencies jsonb := '[]'::jsonb;
  v_currency_has_activity boolean;
  v_report_has_activity boolean := false;
  v_income_minor numeric;
  v_expense_minor numeric;
  v_income_count bigint;
  v_expense_count bigint;
  v_net_cash_flow_minor numeric;
  v_income_categories jsonb;
  v_expense_categories jsonb;
  v_highest_expense jsonb;
  v_outstanding_debt_minor numeric;
  v_outstanding_credit_minor numeric;
  v_borrowed_principal_minor numeric;
  v_repaid_principal_minor numeric;
  v_lent_principal_minor numeric;
  v_collected_principal_minor numeric;
  v_event_count bigint;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_period NOT IN ('today', 'last7', 'last30', 'custom') THEN
    RAISE EXCEPTION 'Invalid reporting period' USING ERRCODE = '22023';
  END IF;
  IF p_period = 'custom'
     AND (p_from_date IS NULL OR p_through_date IS NULL OR p_from_date > p_through_date) THEN
    RAISE EXCEPTION 'A valid custom date range is required' USING ERRCODE = '22023';
  END IF;

  SELECT count(*) INTO v_workspace_count
  FROM public.workspace_members AS wm
  JOIN public.workspaces AS w ON w.id = wm.workspace_id AND w.archived_at IS NULL
  WHERE wm.user_id = v_user_id AND wm.status = 'active';
  IF v_workspace_count <> 1 THEN
    RAISE EXCEPTION 'A single active workspace is required' USING ERRCODE = 'P0002';
  END IF;

  SELECT w.id, coalesce(nullif(w.timezone, ''), 'UTC'),
         coalesce(us.preferred_currency, w.reporting_currency)
    INTO v_workspace_id, v_timezone, v_preferred_currency
  FROM public.workspace_members AS wm
  JOIN public.workspaces AS w ON w.id = wm.workspace_id AND w.archived_at IS NULL
  LEFT JOIN public.user_settings AS us ON us.user_id = wm.user_id
  WHERE wm.user_id = v_user_id AND wm.status = 'active';

  IF NOT private.has_workspace_role(v_workspace_id, ARRAY['owner', 'editor', 'viewer']) THEN
    RAISE EXCEPTION 'Workspace membership required' USING ERRCODE = '42501';
  END IF;

  IF p_period = 'custom' THEN
    v_from_date := p_from_date;
    v_through_date := p_through_date;
  ELSE
    v_through_date := (now() AT TIME ZONE v_timezone)::date;
    v_from_date := v_through_date - CASE p_period WHEN 'today' THEN 0 WHEN 'last7' THEN 6 ELSE 29 END;
  END IF;
  v_from_at := v_from_date::timestamp AT TIME ZONE v_timezone;
  v_to_exclusive := (v_through_date + 1)::timestamp AT TIME ZONE v_timezone;

  FOR v_currency_code IN
    SELECT currency_code
    FROM (
      SELECT t.currency_code
      FROM public.transactions AS t
      WHERE t.workspace_id = v_workspace_id
        AND t.status = 'posted'
        AND t.transaction_type IN ('income', 'expense')
        AND t.transaction_date >= v_from_at
        AND t.transaction_date < v_to_exclusive
      UNION
      SELECT r.currency_code
      FROM public.debt_credit_records AS r
      WHERE r.workspace_id = v_workspace_id AND r.outstanding_minor > 0
      UNION
      SELECT e.currency_code
      FROM public.debt_credit_events AS e
      WHERE e.workspace_id = v_workspace_id
        AND e.transaction_date >= v_from_at
        AND e.transaction_date < v_to_exclusive
      UNION
      SELECT v_preferred_currency WHERE v_preferred_currency IS NOT NULL
    ) AS report_currencies
    ORDER BY currency_code
  LOOP
    SELECT
      coalesce(sum(t.amount_minor) FILTER (WHERE t.transaction_type = 'income'), 0),
      coalesce(sum(t.amount_minor) FILTER (WHERE t.transaction_type = 'expense'), 0),
      count(*) FILTER (WHERE t.transaction_type = 'income'),
      count(*) FILTER (WHERE t.transaction_type = 'expense')
    INTO v_income_minor, v_expense_minor, v_income_count, v_expense_count
    FROM public.transactions AS t
    WHERE t.workspace_id = v_workspace_id
      AND t.currency_code = v_currency_code
      AND t.status = 'posted'
      AND t.transaction_type IN ('income', 'expense')
      AND t.transaction_date >= v_from_at
      AND t.transaction_date < v_to_exclusive;

    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'category', category_totals.category_name,
      'amount_minor', category_totals.amount_minor::text,
      'percentage', CASE WHEN v_income_minor = 0 THEN 0::numeric
        ELSE round(category_totals.amount_minor * 100 / v_income_minor, 1) END
    ) ORDER BY category_totals.amount_minor DESC, category_totals.category_name), '[]'::jsonb)
    INTO v_income_categories
    FROM (
      SELECT coalesce(c.name, 'Uncategorized') AS category_name,
        sum(CASE WHEN s.id IS NULL THEN t.amount_minor::numeric ELSE s.amount_minor::numeric END) AS amount_minor
      FROM public.transactions AS t
      LEFT JOIN public.transaction_splits AS s
        ON s.transaction_id = t.id AND s.workspace_id = t.workspace_id
      LEFT JOIN public.categories AS c
        ON c.id = s.category_id AND c.workspace_id = s.workspace_id
      WHERE t.workspace_id = v_workspace_id AND t.currency_code = v_currency_code
        AND t.status = 'posted' AND t.transaction_type = 'income'
        AND t.transaction_date >= v_from_at AND t.transaction_date < v_to_exclusive
      GROUP BY coalesce(c.name, 'Uncategorized')
    ) AS category_totals;

    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'category', category_totals.category_name,
      'amount_minor', category_totals.amount_minor::text,
      'percentage', CASE WHEN v_expense_minor = 0 THEN 0::numeric
        ELSE round(category_totals.amount_minor * 100 / v_expense_minor, 1) END
    ) ORDER BY category_totals.amount_minor DESC, category_totals.category_name), '[]'::jsonb)
    INTO v_expense_categories
    FROM (
      SELECT coalesce(c.name, 'Uncategorized') AS category_name,
        sum(CASE WHEN s.id IS NULL THEN t.amount_minor::numeric ELSE s.amount_minor::numeric END) AS amount_minor
      FROM public.transactions AS t
      LEFT JOIN public.transaction_splits AS s
        ON s.transaction_id = t.id AND s.workspace_id = t.workspace_id
      LEFT JOIN public.categories AS c
        ON c.id = s.category_id AND c.workspace_id = s.workspace_id
      WHERE t.workspace_id = v_workspace_id AND t.currency_code = v_currency_code
        AND t.status = 'posted' AND t.transaction_type = 'expense'
        AND t.transaction_date >= v_from_at AND t.transaction_date < v_to_exclusive
      GROUP BY coalesce(c.name, 'Uncategorized')
    ) AS category_totals;

    SELECT jsonb_build_object(
      'amount_minor', t.amount_minor,
      'description', t.description,
      'transaction_date', t.transaction_date
    ) INTO v_highest_expense
    FROM public.transactions AS t
    WHERE t.workspace_id = v_workspace_id AND t.currency_code = v_currency_code
      AND t.status = 'posted' AND t.transaction_type = 'expense'
      AND t.transaction_date >= v_from_at AND t.transaction_date < v_to_exclusive
    ORDER BY t.amount_minor DESC, t.transaction_date DESC, t.id DESC
    LIMIT 1;

    SELECT
      coalesce(sum(r.outstanding_minor) FILTER (WHERE r.record_type = 'debt'), 0),
      coalesce(sum(r.outstanding_minor) FILTER (WHERE r.record_type = 'credit'), 0)
    INTO v_outstanding_debt_minor, v_outstanding_credit_minor
    FROM public.debt_credit_records AS r
    WHERE r.workspace_id = v_workspace_id AND r.currency_code = v_currency_code;

    SELECT
      coalesce(sum(e.principal_minor) FILTER (WHERE r.record_type = 'debt' AND e.event_type = 'opened'), 0),
      coalesce(sum(e.principal_minor) FILTER (WHERE r.record_type = 'debt' AND e.event_type = 'repayment'), 0),
      coalesce(sum(e.principal_minor) FILTER (WHERE r.record_type = 'credit' AND e.event_type = 'opened'), 0),
      coalesce(sum(e.principal_minor) FILTER (WHERE r.record_type = 'credit' AND e.event_type = 'collection'), 0),
      count(*)
    INTO v_borrowed_principal_minor, v_repaid_principal_minor,
         v_lent_principal_minor, v_collected_principal_minor, v_event_count
    FROM public.debt_credit_events AS e
    JOIN public.debt_credit_records AS r
      ON r.id = e.obligation_id AND r.workspace_id = e.workspace_id
    WHERE e.workspace_id = v_workspace_id AND e.currency_code = v_currency_code
      AND e.transaction_date >= v_from_at AND e.transaction_date < v_to_exclusive;

    v_net_cash_flow_minor := v_income_minor - v_expense_minor;
    v_currency_has_activity := v_income_count + v_expense_count + v_event_count > 0;
    v_report_has_activity := v_report_has_activity OR v_currency_has_activity;
    v_currencies := v_currencies || jsonb_build_array(jsonb_build_object(
      'currency_code', v_currency_code,
      'income_minor', v_income_minor::text,
      'income_count', v_income_count,
      'income_categories', v_income_categories,
      'expense_minor', v_expense_minor::text,
      'expense_count', v_expense_count,
      'expense_categories', v_expense_categories,
      'net_cash_flow_minor', v_net_cash_flow_minor::text,
      'highest_expense', v_highest_expense,
      'outstanding_debt_minor', v_outstanding_debt_minor::text,
      'outstanding_credit_minor', v_outstanding_credit_minor::text,
      'borrowed_principal_minor', v_borrowed_principal_minor::text,
      'repaid_principal_minor', v_repaid_principal_minor::text,
      'lent_principal_minor', v_lent_principal_minor::text,
      'collected_principal_minor', v_collected_principal_minor::text,
      'has_activity', v_currency_has_activity
    ));
  END LOOP;

  RETURN jsonb_build_object(
    'period', p_period,
    'timezone', v_timezone,
    'from_date', v_from_date,
    'through_date', v_through_date,
    'from', v_from_at,
    'to_exclusive', v_to_exclusive,
    'has_activity', v_report_has_activity,
    'currencies', v_currencies
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.get_workspace_financial_report(
  p_period text,
  p_from_date date DEFAULT NULL,
  p_through_date date DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_workspace_id uuid;
  v_workspace_count integer;
  v_timezone text;
  v_preferred_currency text;
  v_from_date date;
  v_through_date date;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_period IS NULL OR p_period NOT IN ('today', 'last7', 'last30', 'custom') THEN
    RAISE EXCEPTION 'Invalid reporting period' USING ERRCODE = '22023';
  END IF;
  IF p_period = 'custom'
     AND (p_from_date IS NULL OR p_through_date IS NULL OR p_from_date > p_through_date) THEN
    RAISE EXCEPTION 'A valid custom date range is required' USING ERRCODE = '22023';
  END IF;

  SELECT count(*) INTO v_workspace_count
  FROM public.workspace_members AS wm
  JOIN public.workspaces AS w ON w.id = wm.workspace_id AND w.archived_at IS NULL
  WHERE wm.user_id = v_user_id AND wm.status = 'active';
  IF v_workspace_count <> 1 THEN
    RAISE EXCEPTION 'A single active workspace is required' USING ERRCODE = 'P0002';
  END IF;

  SELECT w.id, coalesce(nullif(w.timezone, ''), 'UTC'),
         coalesce(us.preferred_currency, w.reporting_currency)
    INTO v_workspace_id, v_timezone, v_preferred_currency
  FROM public.workspace_members AS wm
  JOIN public.workspaces AS w ON w.id = wm.workspace_id AND w.archived_at IS NULL
  LEFT JOIN public.user_settings AS us ON us.user_id = wm.user_id
  WHERE wm.user_id = v_user_id AND wm.status = 'active';
  IF NOT private.has_workspace_role(v_workspace_id, ARRAY['owner', 'editor', 'viewer']) THEN
    RAISE EXCEPTION 'Workspace membership required' USING ERRCODE = '42501';
  END IF;

  IF p_period = 'custom' THEN
    v_from_date := p_from_date;
    v_through_date := p_through_date;
  ELSE
    v_through_date := (now() AT TIME ZONE v_timezone)::date;
    v_from_date := v_through_date - CASE p_period WHEN 'today' THEN 0 WHEN 'last7' THEN 6 ELSE 29 END;
  END IF;

  RETURN private.calculate_workspace_financial_report(
    v_workspace_id,
    v_preferred_currency,
    v_timezone,
    p_period,
    v_from_date,
    v_through_date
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
  JOIN public.workspace_members AS wm ON wm.workspace_id = w.id AND wm.user_id = v_user_id AND wm.status = 'active'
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
    WHEN v_currency IN ('BIF','CLP','DJF','GNF','ISK','JPY','KMF','KRW','PYG','RWF','UGX','UYI','VND','VUV','XAF','XOF','XPF') THEN 0
    WHEN v_currency IN ('BHD','IQD','JOD','KWD','LYD','OMR','TND') THEN 3 ELSE 2 END;
  IF p_amount <> trunc(p_amount, v_minor_units)
     OR p_amount * power(10::numeric, v_minor_units) > 9000000000000000 THEN
    RAISE EXCEPTION 'Amount has unsupported precision or exceeds the ledger limit' USING ERRCODE = '22003';
  END IF;
  v_principal_minor := (p_amount * power(10::numeric, v_minor_units))::bigint;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_workspace_id::text || ':' || p_idempotency_key::text, 0));
  SELECT e.* INTO v_existing_event FROM public.debt_credit_events AS e
  WHERE e.workspace_id = p_workspace_id AND e.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    SELECT r.id INTO v_obligation_id FROM public.debt_credit_records AS r
    WHERE r.id = v_existing_event.obligation_id AND r.record_type = p_record_type
      AND r.person_name = v_person_name AND r.original_principal_minor = v_principal_minor
      AND r.currency_code = v_currency AND r.description = v_description
      AND r.opened_on = p_opened_on AND r.due_on IS NOT DISTINCT FROM p_due_on;
    IF NOT FOUND OR v_existing_event.event_type <> 'opened' THEN
      RAISE EXCEPTION 'Idempotency key already used for different details' USING ERRCODE = '23505';
    END IF;
    RETURN jsonb_build_object('id', v_obligation_id, 'balance_minor', v_existing_event.balance_after_minor,
      'original_principal_minor', v_principal_minor, 'currency_code', v_currency,
      'status', v_existing_event.status_after, 'duplicate', true);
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
    RAISE EXCEPTION 'Opening date precedes account opening date' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.financial_accounts (
    workspace_id, name, account_type, account_class, currency_code, opening_at, is_active, description
  ) VALUES (
    p_workspace_id,
    left(CASE WHEN p_record_type = 'debt' THEN 'Debt payable: ' ELSE 'Receivable: ' END || v_person_name, 100),
    CASE WHEN p_record_type = 'debt' THEN 'liability' ELSE 'other_asset' END,
    CASE WHEN p_record_type = 'debt' THEN 'liability' ELSE 'asset' END,
    v_currency, v_transaction_date, false, 'Web-managed debt/credit counterparty ledger account'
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
  );

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source, metadata)
  VALUES (v_user_id, p_workspace_id, 'debt_credit.opened', 'debt_credit', v_obligation_id, 'web',
    jsonb_build_object('record_type', p_record_type, 'principal_minor', v_principal_minor));

  RETURN jsonb_build_object('id', v_obligation_id, 'record_type', p_record_type,
    'person_name', v_person_name, 'original_principal_minor', v_principal_minor,
    'balance_minor', v_principal_minor, 'currency_code', v_currency,
    'opened_on', p_opened_on, 'due_on', p_due_on, 'status', 'outstanding', 'duplicate', false);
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
  FROM public.workspaces AS w WHERE w.id = p_workspace_id AND w.archived_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Workspace not found' USING ERRCODE = '42501'; END IF;
  v_workspace_timezone := coalesce(nullif(v_workspace_timezone, ''), 'UTC');
  v_event_at := p_event_date::timestamp AT TIME ZONE v_workspace_timezone;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_workspace_id::text || ':' || p_idempotency_key::text, 0));
  SELECT e.* INTO v_existing_event FROM public.debt_credit_events AS e
  WHERE e.workspace_id = p_workspace_id AND e.idempotency_key = p_idempotency_key;
  IF FOUND THEN
    IF v_existing_event.obligation_id <> p_obligation_id THEN
      RAISE EXCEPTION 'Idempotency key already used for different details' USING ERRCODE = '23505';
    END IF;
    SELECT r.* INTO v_record FROM public.debt_credit_records AS r
    WHERE r.id = p_obligation_id AND r.workspace_id = p_workspace_id;
    RETURN jsonb_build_object('event_id', v_existing_event.id, 'id', v_record.id,
      'record_type', v_record.record_type, 'person_name', v_record.person_name,
      'original_principal_minor', v_record.original_principal_minor,
      'principal_minor', v_existing_event.principal_minor,
      'interest_minor', v_existing_event.interest_minor, 'fees_minor', v_existing_event.fees_minor,
      'balance_minor', v_record.outstanding_minor, 'currency_code', v_record.currency_code,
      'status', v_record.status, 'duplicate', true);
  END IF;

  SELECT r.* INTO v_record FROM public.debt_credit_records AS r
  WHERE r.id = p_obligation_id AND r.workspace_id = p_workspace_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Debt or credit record not found' USING ERRCODE = '42501'; END IF;
  IF p_event_date < v_record.opened_on
     OR p_event_date > (now() AT TIME ZONE v_workspace_timezone)::date
     OR v_record.status = 'settled' THEN
    RAISE EXCEPTION 'Settlement date or record status is invalid' USING ERRCODE = '22023';
  END IF;

  v_minor_units := CASE
    WHEN v_record.currency_code IN ('BIF','CLP','DJF','GNF','ISK','JPY','KMF','KRW','PYG','RWF','UGX','UYI','VND','VUV','XAF','XOF','XPF') THEN 0
    WHEN v_record.currency_code IN ('BHD','IQD','JOD','KWD','LYD','OMR','TND') THEN 3 ELSE 2 END;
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

CREATE OR REPLACE FUNCTION public.web_edit_debt_credit(
  p_workspace_id uuid,
  p_obligation_id uuid,
  p_person_name text,
  p_description text,
  p_due_on date
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_record public.debt_credit_records%ROWTYPE;
  v_person_name text := btrim(coalesce(p_person_name, ''));
  v_description text := btrim(coalesce(p_description, ''));
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF length(v_person_name) NOT BETWEEN 1 AND 120 OR length(v_description) > 500 THEN
    RAISE EXCEPTION 'Invalid debt/credit detail values' USING ERRCODE = '22023';
  END IF;
  SELECT r.* INTO v_record FROM public.debt_credit_records AS r
  WHERE r.id = p_obligation_id AND r.workspace_id = p_workspace_id FOR UPDATE;
  IF NOT FOUND OR v_record.status = 'settled' THEN
    RAISE EXCEPTION 'Open debt or credit record not found' USING ERRCODE = 'P0002';
  END IF;
  IF p_due_on IS NOT NULL AND p_due_on < v_record.opened_on THEN
    RAISE EXCEPTION 'Due date cannot precede opening date' USING ERRCODE = '22023';
  END IF;
  UPDATE public.debt_credit_records
  SET person_name = v_person_name, description = v_description, due_on = p_due_on
  WHERE id = p_obligation_id AND workspace_id = p_workspace_id;
  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, p_workspace_id, 'debt_credit.updated', 'debt_credit', p_obligation_id, 'web');
  RETURN true;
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
  v_replacement public.transactions%ROWTYPE;
  v_reversal_id uuid;
  v_replacement_id uuid;
  v_splits jsonb := coalesce(p_splits, '[]'::jsonb);
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_original_transaction_id IS NULL OR p_transaction_type NOT IN ('income', 'expense')
     OR p_amount_minor IS NULL OR p_amount_minor < 1 OR p_amount_minor > 9000000000000000
     OR p_currency_code !~ '^[A-Z]{3}$' OR p_transaction_date IS NULL
     OR p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 1 AND 150
     OR jsonb_typeof(v_splits) <> 'array' OR jsonb_array_length(v_splits) > 100 THEN
    RAISE EXCEPTION 'Invalid transaction correction' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_workspace_id::text || ':' || p_idempotency_key, 0));
  SELECT * INTO v_original FROM public.transactions
  WHERE id = p_original_transaction_id AND workspace_id = p_workspace_id FOR UPDATE;
  IF NOT FOUND OR v_original.transaction_type NOT IN ('income', 'expense') THEN
    RAISE EXCEPTION 'Income or expense transaction not found' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_replacement FROM public.transactions
  WHERE workspace_id = p_workspace_id AND source = 'web'
    AND idempotency_key = 'edit:' || p_idempotency_key || ':replacement';
  IF FOUND THEN
    IF v_original.status <> 'reversed'
       OR v_replacement.transaction_type <> p_transaction_type
       OR v_replacement.amount_minor <> p_amount_minor
       OR v_replacement.currency_code <> p_currency_code
       OR v_replacement.description <> coalesce(p_description, '') THEN
      RAISE EXCEPTION 'Idempotency key was already used for different correction details' USING ERRCODE = '23505';
    END IF;
    SELECT id INTO v_reversal_id FROM public.transactions
    WHERE reversed_transaction_id = p_original_transaction_id AND workspace_id = p_workspace_id;
    RETURN jsonb_build_object('reversal_id', v_reversal_id, 'transaction_id', v_replacement.id, 'duplicate', true);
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
    p_transaction_date, coalesce(p_description, ''), NULL,
    'edit:' || p_idempotency_key || ':replacement', v_splits, NULL
  );
  RETURN jsonb_build_object('reversal_id', v_reversal_id, 'transaction_id', v_replacement_id, 'duplicate', false);
END;
$$;

REVOKE ALL ON FUNCTION private.calculate_workspace_financial_report(uuid, text, text, text, date, date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.get_workspace_financial_report(text, date, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.web_create_debt_credit(uuid, text, text, numeric, text, date, date, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.web_settle_debt_credit(uuid, uuid, numeric, numeric, numeric, date, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.web_edit_debt_credit(uuid, uuid, text, text, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.correct_income_expense(uuid, uuid, uuid, text, bigint, text, timestamptz, text, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_workspace_financial_report(text, date, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.web_create_debt_credit(uuid, text, text, numeric, text, date, date, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.web_settle_debt_credit(uuid, uuid, numeric, numeric, numeric, date, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.web_edit_debt_credit(uuid, uuid, text, text, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.correct_income_expense(uuid, uuid, uuid, text, bigint, text, timestamptz, text, text, jsonb) TO authenticated;
