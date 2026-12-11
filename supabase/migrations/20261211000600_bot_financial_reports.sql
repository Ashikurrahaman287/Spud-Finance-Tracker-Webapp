CREATE INDEX transactions_workspace_currency_date_report_idx
  ON public.transactions (workspace_id, currency_code, transaction_date)
  WHERE status = 'posted' AND transaction_type IN ('income', 'expense');
CREATE INDEX debt_credit_events_workspace_currency_date_report_idx
  ON public.debt_credit_events (workspace_id, currency_code, transaction_date, event_type);

CREATE OR REPLACE FUNCTION private.financial_report_window(
  p_period text,
  p_as_of_date date,
  p_timezone text
)
RETURNS TABLE (
  from_date date,
  through_date date,
  from_at timestamptz,
  to_exclusive timestamptz
)
LANGUAGE plpgsql
STABLE
SET search_path = pg_catalog, public, private
AS $$
DECLARE
  v_days_back integer;
  v_timezone text := coalesce(nullif(p_timezone, ''), 'UTC');
BEGIN
  IF p_period IS NULL OR p_period NOT IN ('today', 'last7', 'last30')
     OR p_as_of_date IS NULL THEN
    RAISE EXCEPTION 'Invalid financial report window' USING ERRCODE = '22023';
  END IF;

  v_days_back := CASE p_period WHEN 'today' THEN 0 WHEN 'last7' THEN 6 ELSE 29 END;
  RETURN QUERY
  SELECT
    p_as_of_date - v_days_back,
    p_as_of_date,
    (p_as_of_date - v_days_back)::timestamp AT TIME ZONE v_timezone,
    (p_as_of_date + 1)::timestamp AT TIME ZONE v_timezone;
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
  v_timezone text;
  v_as_of_date date;
  v_window record;
  v_currency_code text;
  v_currencies jsonb := '[]'::jsonb;
  v_currency_has_activity boolean;
  v_report_has_activity boolean := false;
  v_income_minor bigint;
  v_expense_minor bigint;
  v_income_count bigint;
  v_expense_count bigint;
  v_net_cash_flow_minor bigint;
  v_income_categories jsonb;
  v_expense_categories jsonb;
  v_highest_expense jsonb;
  v_outstanding_debt_minor bigint;
  v_outstanding_credit_minor bigint;
  v_borrowed_principal_minor bigint;
  v_repaid_principal_minor bigint;
  v_lent_principal_minor bigint;
  v_collected_principal_minor bigint;
  v_event_count bigint;
BEGIN
  IF p_period IS NULL OR p_period NOT IN ('today', 'last7', 'last30') THEN
    RAISE EXCEPTION 'Invalid reporting period' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, false);
  v_timezone := coalesce(nullif(v_context.workspace_timezone, ''), 'UTC');
  v_as_of_date := (now() AT TIME ZONE v_timezone)::date;
  SELECT * INTO v_window
  FROM private.financial_report_window(p_period, v_as_of_date, v_timezone);

  FOR v_currency_code IN
    SELECT currency_code
    FROM (
      SELECT t.currency_code
      FROM public.transactions AS t
      WHERE t.workspace_id = v_context.workspace_id
        AND t.status = 'posted'
        AND t.transaction_type IN ('income', 'expense')
        AND t.transaction_date >= v_window.from_at
        AND t.transaction_date < v_window.to_exclusive
      UNION
      SELECT r.currency_code
      FROM public.debt_credit_records AS r
      WHERE r.workspace_id = v_context.workspace_id
        AND r.outstanding_minor > 0
      UNION
      SELECT e.currency_code
      FROM public.debt_credit_events AS e
      WHERE e.workspace_id = v_context.workspace_id
        AND e.transaction_date >= v_window.from_at
        AND e.transaction_date < v_window.to_exclusive
      UNION
      SELECT v_context.preferred_currency
      WHERE v_context.preferred_currency IS NOT NULL
    ) AS report_currencies
    ORDER BY currency_code
  LOOP
    SELECT
      coalesce(sum(t.amount_minor) FILTER (WHERE t.transaction_type = 'income'), 0)::bigint,
      coalesce(sum(t.amount_minor) FILTER (WHERE t.transaction_type = 'expense'), 0)::bigint,
      count(*) FILTER (WHERE t.transaction_type = 'income'),
      count(*) FILTER (WHERE t.transaction_type = 'expense')
    INTO v_income_minor, v_expense_minor, v_income_count, v_expense_count
    FROM public.transactions AS t
    WHERE t.workspace_id = v_context.workspace_id
      AND t.currency_code = v_currency_code
      AND t.status = 'posted'
      AND t.transaction_type IN ('income', 'expense')
      AND t.transaction_date >= v_window.from_at
      AND t.transaction_date < v_window.to_exclusive;

    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'category', category_totals.category_name,
      'amount_minor', category_totals.amount_minor,
      'percentage', CASE
        WHEN v_income_minor = 0 THEN 0::numeric
        ELSE round(category_totals.amount_minor::numeric * 100 / v_income_minor, 1)
      END
    ) ORDER BY category_totals.amount_minor DESC, category_totals.category_name), '[]'::jsonb)
    INTO v_income_categories
    FROM (
      SELECT coalesce(c.name, 'Uncategorized') AS category_name,
        sum(CASE WHEN s.id IS NULL THEN t.amount_minor ELSE s.amount_minor END)::bigint AS amount_minor
      FROM public.transactions AS t
      LEFT JOIN public.transaction_splits AS s
        ON s.transaction_id = t.id AND s.workspace_id = t.workspace_id
      LEFT JOIN public.categories AS c
        ON c.id = s.category_id AND c.workspace_id = s.workspace_id
      WHERE t.workspace_id = v_context.workspace_id
        AND t.currency_code = v_currency_code
        AND t.status = 'posted'
        AND t.transaction_type = 'income'
        AND t.transaction_date >= v_window.from_at
        AND t.transaction_date < v_window.to_exclusive
      GROUP BY coalesce(c.name, 'Uncategorized')
    ) AS category_totals;

    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'category', category_totals.category_name,
      'amount_minor', category_totals.amount_minor,
      'percentage', CASE
        WHEN v_expense_minor = 0 THEN 0::numeric
        ELSE round(category_totals.amount_minor::numeric * 100 / v_expense_minor, 1)
      END
    ) ORDER BY category_totals.amount_minor DESC, category_totals.category_name), '[]'::jsonb)
    INTO v_expense_categories
    FROM (
      SELECT coalesce(c.name, 'Uncategorized') AS category_name,
        sum(CASE WHEN s.id IS NULL THEN t.amount_minor ELSE s.amount_minor END)::bigint AS amount_minor
      FROM public.transactions AS t
      LEFT JOIN public.transaction_splits AS s
        ON s.transaction_id = t.id AND s.workspace_id = t.workspace_id
      LEFT JOIN public.categories AS c
        ON c.id = s.category_id AND c.workspace_id = s.workspace_id
      WHERE t.workspace_id = v_context.workspace_id
        AND t.currency_code = v_currency_code
        AND t.status = 'posted'
        AND t.transaction_type = 'expense'
        AND t.transaction_date >= v_window.from_at
        AND t.transaction_date < v_window.to_exclusive
      GROUP BY coalesce(c.name, 'Uncategorized')
    ) AS category_totals;

    SELECT jsonb_build_object(
      'amount_minor', t.amount_minor,
      'description', t.description,
      'transaction_date', t.transaction_date
    ) INTO v_highest_expense
    FROM public.transactions AS t
    WHERE t.workspace_id = v_context.workspace_id
      AND t.currency_code = v_currency_code
      AND t.status = 'posted'
      AND t.transaction_type = 'expense'
      AND t.transaction_date >= v_window.from_at
      AND t.transaction_date < v_window.to_exclusive
    ORDER BY t.amount_minor DESC, t.transaction_date DESC, t.id DESC
    LIMIT 1;

    SELECT
      coalesce(sum(r.outstanding_minor) FILTER (WHERE r.record_type = 'debt'), 0)::bigint,
      coalesce(sum(r.outstanding_minor) FILTER (WHERE r.record_type = 'credit'), 0)::bigint
    INTO v_outstanding_debt_minor, v_outstanding_credit_minor
    FROM public.debt_credit_records AS r
    WHERE r.workspace_id = v_context.workspace_id
      AND r.currency_code = v_currency_code;

    SELECT
      coalesce(sum(e.principal_minor) FILTER (
        WHERE r.record_type = 'debt' AND e.event_type = 'opened'
      ), 0)::bigint,
      coalesce(sum(e.principal_minor) FILTER (
        WHERE r.record_type = 'debt' AND e.event_type = 'repayment'
      ), 0)::bigint,
      coalesce(sum(e.principal_minor) FILTER (
        WHERE r.record_type = 'credit' AND e.event_type = 'opened'
      ), 0)::bigint,
      coalesce(sum(e.principal_minor) FILTER (
        WHERE r.record_type = 'credit' AND e.event_type = 'collection'
      ), 0)::bigint,
      count(*)
    INTO v_borrowed_principal_minor, v_repaid_principal_minor,
         v_lent_principal_minor, v_collected_principal_minor, v_event_count
    FROM public.debt_credit_events AS e
    JOIN public.debt_credit_records AS r
      ON r.id = e.obligation_id AND r.workspace_id = e.workspace_id
    WHERE e.workspace_id = v_context.workspace_id
      AND e.currency_code = v_currency_code
      AND e.transaction_date >= v_window.from_at
      AND e.transaction_date < v_window.to_exclusive;

    v_net_cash_flow_minor := v_income_minor - v_expense_minor;
    v_currency_has_activity := v_income_count + v_expense_count + v_event_count > 0;
    v_report_has_activity := v_report_has_activity OR v_currency_has_activity;
    v_currencies := v_currencies || jsonb_build_array(jsonb_build_object(
      'currency_code', v_currency_code,
      'income_minor', v_income_minor,
      'income_count', v_income_count,
      'income_categories', v_income_categories,
      'expense_minor', v_expense_minor,
      'expense_count', v_expense_count,
      'expense_categories', v_expense_categories,
      'net_cash_flow_minor', v_net_cash_flow_minor,
      'highest_expense', v_highest_expense,
      'outstanding_debt_minor', v_outstanding_debt_minor,
      'outstanding_credit_minor', v_outstanding_credit_minor,
      'borrowed_principal_minor', v_borrowed_principal_minor,
      'repaid_principal_minor', v_repaid_principal_minor,
      'lent_principal_minor', v_lent_principal_minor,
      'collected_principal_minor', v_collected_principal_minor,
      'has_activity', v_currency_has_activity
    ));
  END LOOP;

  RETURN jsonb_build_object(
    'period', p_period,
    'timezone', v_timezone,
    'from_date', v_window.from_date,
    'through_date', v_window.through_date,
    'from', v_window.from_at,
    'to_exclusive', v_window.to_exclusive,
    'has_activity', v_report_has_activity,
    'currencies', v_currencies
  );
END;
$$;

REVOKE ALL ON FUNCTION private.financial_report_window(text, date, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.financial_report_window(text, date, text) TO service_role;