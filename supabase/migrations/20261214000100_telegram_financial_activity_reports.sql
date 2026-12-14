CREATE OR REPLACE FUNCTION public.bot_get_financial_activity(
  p_telegram_user_id bigint,
  p_period text,
  p_month_start date,
  p_offset integer,
  p_limit integer,
  p_snapshot_at timestamptz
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
  v_snapshot_at timestamptz := coalesce(p_snapshot_at, now());
  v_as_of_date date;
  v_from_date date;
  v_through_date date;
  v_from_at timestamptz;
  v_to_exclusive timestamptz;
  v_total_records bigint;
  v_records jsonb;
  v_currencies jsonb;
  v_accounts jsonb;
BEGIN
  IF p_period IS NULL OR p_period NOT IN ('today', 'last7', 'last30', 'month')
     OR p_offset IS NULL OR p_offset < 0 OR p_offset > 50000
     OR p_limit IS NULL OR p_limit < 1 OR p_limit > 250
     OR (p_period = 'month' AND (
       p_month_start IS NULL
       OR extract(day FROM p_month_start) <> 1
       OR p_month_start < DATE '1900-01-01'
       OR p_month_start > DATE '9998-12-01'
     ))
     OR (p_period <> 'month' AND p_month_start IS NOT NULL) THEN
    RAISE EXCEPTION 'Invalid financial activity request' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, false);
  v_timezone := coalesce(nullif(v_context.workspace_timezone, ''), 'UTC');
  v_as_of_date := (v_snapshot_at AT TIME ZONE v_timezone)::date;

  IF p_period = 'month' THEN
    IF p_month_start > date_trunc('month', v_as_of_date)::date THEN
      RAISE EXCEPTION 'Future financial reports are not available' USING ERRCODE = '22023';
    END IF;
    v_from_date := p_month_start;
    v_through_date := (p_month_start + interval '1 month' - interval '1 day')::date;
    v_from_at := v_from_date::timestamp AT TIME ZONE v_timezone;
    v_to_exclusive := (v_through_date + 1)::timestamp AT TIME ZONE v_timezone;
  ELSE
    SELECT
      report_window.from_date,
      report_window.through_date,
      report_window.from_at,
      report_window.to_exclusive
      INTO v_from_date, v_through_date, v_from_at, v_to_exclusive
    FROM private.financial_report_window(p_period, v_as_of_date, v_timezone) AS report_window;
  END IF;

  WITH logical_records AS MATERIALIZED (
    SELECT
      t.id::text AS record_id,
      t.transaction_date AS occurred_at,
      (t.transaction_date AT TIME ZONE v_timezone)::date AS local_date,
      'transaction'::text AS record_kind,
      CASE
        WHEN t.reversed_transaction_id IS NOT NULL THEN 'reversal_' || t.transaction_type
        WHEN t.status = 'reversed' AND t.updated_at <= v_snapshot_at
          THEN 'reversed_' || t.transaction_type
        ELSE t.transaction_type
      END AS record_type,
      CASE
        WHEN t.reversed_transaction_id IS NOT NULL
          OR (t.status = 'reversed' AND t.updated_at <= v_snapshot_at) THEN 'Reversal'
        WHEN t.transaction_type = 'transfer' THEN 'Transfer'
        ELSE coalesce(category_names.category, 'Uncategorized')
      END AS category,
      coalesce(nullif(btrim(t.description), ''), 'No note') AS description,
      t.currency_code,
      CASE
        WHEN t.transaction_type = 'income' THEN coalesce(ledger.signed_amount_minor, 0)
        WHEN t.transaction_type = 'expense' THEN -coalesce(ledger.signed_amount_minor, 0)
        ELSE t.amount_minor::numeric
      END AS amount_minor,
      NULL::numeric AS principal_minor,
      NULL::numeric AS interest_minor,
      NULL::numeric AS fees_minor,
      NULL::numeric AS balance_after_minor,
      coalesce(ledger.account_name, 'No account') AS account_name,
      t.reversed_transaction_id::text AS related_id,
      CASE
        WHEN t.reversed_transaction_id IS NULL THEN '[]'::jsonb
        ELSE jsonb_build_array(t.reversed_transaction_id::text)
      END AS related_transaction_ids,
      CASE
        WHEN t.status = 'reversed' AND t.updated_at <= v_snapshot_at THEN 'reversed'
        ELSE 'posted'
      END AS status,
      t.reversed_transaction_id IS NOT NULL AS is_reversal,
      t.source
    FROM public.transactions AS t
    LEFT JOIN LATERAL (
      SELECT
        sum(e.amount_minor)::numeric AS signed_amount_minor,
        string_agg(DISTINCT a.name, ', ' ORDER BY a.name) AS account_name
      FROM public.account_entries AS e
      JOIN public.financial_accounts AS a
        ON a.id = e.account_id AND a.workspace_id = e.workspace_id
      WHERE e.transaction_id = t.id
        AND e.workspace_id = t.workspace_id
        AND e.created_at <= v_snapshot_at
    ) AS ledger ON true
    LEFT JOIN LATERAL (
      SELECT string_agg(DISTINCT c.name, ', ' ORDER BY c.name) AS category
      FROM public.transaction_splits AS s
      JOIN public.categories AS c
        ON c.id = s.category_id AND c.workspace_id = s.workspace_id
      WHERE s.transaction_id = t.id AND s.workspace_id = t.workspace_id
    ) AS category_names ON true
    WHERE t.workspace_id = v_context.workspace_id
      AND t.transaction_date >= v_from_at
      AND t.transaction_date < v_to_exclusive
      AND t.created_at <= v_snapshot_at
      AND t.status IN ('posted', 'reversed')
      AND (
        t.transaction_type IN ('income', 'expense')
        OR (
          t.transaction_type = 'transfer'
          AND NOT EXISTS (
            SELECT 1
            FROM public.debt_credit_events AS event
            WHERE event.workspace_id = t.workspace_id
              AND event.principal_transaction_id = t.id
              AND event.created_at <= v_snapshot_at
          )
        )
      )

    UNION ALL

    SELECT
      event.id::text AS record_id,
      event.transaction_date AS occurred_at,
      (event.transaction_date AT TIME ZONE v_timezone)::date AS local_date,
      'debt_event'::text AS record_kind,
      CASE
        WHEN obligation.record_type = 'debt' AND event.event_type = 'opened' THEN 'debt_received'
        WHEN obligation.record_type = 'debt' THEN 'debt_repaid'
        WHEN event.event_type = 'opened' THEN 'credit_given'
        ELSE 'credit_collected'
      END AS record_type,
      CASE
        WHEN obligation.record_type = 'debt' AND event.event_type = 'opened' THEN 'Debt received'
        WHEN obligation.record_type = 'debt' THEN 'Debt repayment'
        WHEN event.event_type = 'opened' THEN 'Credit given'
        ELSE 'Credit received back'
      END AS category,
      CASE
        WHEN obligation.record_type = 'debt' AND event.event_type = 'opened' THEN 'Borrowed from '
        WHEN obligation.record_type = 'debt' THEN 'Repaid to '
        WHEN event.event_type = 'opened' THEN 'Lent to '
        ELSE 'Received back from '
      END || obligation.person_name
        || CASE WHEN nullif(btrim(event.description), '') IS NULL
          THEN '' ELSE ' — ' || btrim(event.description) END AS description,
      event.currency_code,
      event.principal_minor::numeric AS amount_minor,
      event.principal_minor::numeric AS principal_minor,
      event.interest_minor::numeric AS interest_minor,
      event.fees_minor::numeric AS fees_minor,
      event.balance_after_minor::numeric AS balance_after_minor,
      cash_account.name AS account_name,
      event.obligation_id::text AS related_id,
      to_jsonb(array_remove(ARRAY[
        event.principal_transaction_id::text,
        event.interest_transaction_id::text,
        event.fee_transaction_id::text
      ], NULL)) AS related_transaction_ids,
      event.status_after AS status,
      false AS is_reversal,
      NULL::text AS source
    FROM public.debt_credit_events AS event
    JOIN public.debt_credit_records AS obligation
      ON obligation.id = event.obligation_id AND obligation.workspace_id = event.workspace_id
    JOIN public.financial_accounts AS cash_account
      ON cash_account.id = obligation.cash_account_id
     AND cash_account.workspace_id = obligation.workspace_id
    WHERE event.workspace_id = v_context.workspace_id
      AND event.transaction_date >= v_from_at
      AND event.transaction_date < v_to_exclusive
      AND event.created_at <= v_snapshot_at
  )
  SELECT
    (SELECT count(*) FROM logical_records),
    coalesce(
      (
        SELECT jsonb_agg(
          jsonb_build_object(
            'record_id', page.record_id,
            'occurred_at', page.occurred_at,
            'date', page.local_date,
            'kind', page.record_kind,
            'type', page.record_type,
            'category', page.category,
            'description', page.description,
            'currency_code', page.currency_code,
            'amount_minor', page.amount_minor::text,
            'principal_minor', page.principal_minor::text,
            'interest_minor', page.interest_minor::text,
            'fees_minor', page.fees_minor::text,
            'balance_after_minor', page.balance_after_minor::text,
            'account_name', page.account_name,
            'related_id', page.related_id,
            'related_transaction_ids', page.related_transaction_ids,
            'status', page.status,
            'is_reversal', page.is_reversal,
            'source', page.source
          )
          ORDER BY page.occurred_at, page.record_id
        )
        FROM (
          SELECT *
          FROM logical_records
          ORDER BY occurred_at, record_id
          OFFSET p_offset
          LIMIT p_limit
        ) AS page
      ),
      '[]'::jsonb
    )
  INTO v_total_records, v_records;

  WITH account_ledger AS (
    SELECT e.account_id, sum(e.amount_minor)::numeric AS balance_minor
    FROM public.account_entries AS e
    JOIN public.transactions AS t
      ON t.id = e.transaction_id AND t.workspace_id = e.workspace_id
    WHERE e.workspace_id = v_context.workspace_id
      AND e.created_at <= v_snapshot_at
      AND t.created_at <= v_snapshot_at
      AND t.transaction_date < v_to_exclusive
    GROUP BY e.account_id
  ),
  closing_accounts AS (
    SELECT
      account.id,
      account.name,
      account.account_type,
      account.account_class,
      account.currency_code,
      account.opening_balance_minor::numeric
        + coalesce(account_ledger.balance_minor, 0) AS closing_balance_minor
    FROM public.financial_accounts AS account
    LEFT JOIN account_ledger ON account_ledger.account_id = account.id
    WHERE account.workspace_id = v_context.workspace_id
      AND account.created_at <= v_snapshot_at
      AND account.opening_at < v_to_exclusive
  )
  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'account_id', closing_accounts.id,
        'name', closing_accounts.name,
        'account_type', closing_accounts.account_type,
        'account_class', closing_accounts.account_class,
        'currency_code', closing_accounts.currency_code,
        'closing_balance_minor', closing_accounts.closing_balance_minor::text
      )
      ORDER BY closing_accounts.currency_code, closing_accounts.name, closing_accounts.id
    ),
    '[]'::jsonb
  )
  INTO v_accounts
  FROM closing_accounts;

  WITH account_ledger AS (
    SELECT e.account_id, sum(e.amount_minor)::numeric AS balance_minor
    FROM public.account_entries AS e
    JOIN public.transactions AS t
      ON t.id = e.transaction_id AND t.workspace_id = e.workspace_id
    WHERE e.workspace_id = v_context.workspace_id
      AND e.created_at <= v_snapshot_at
      AND t.created_at <= v_snapshot_at
      AND t.transaction_date < v_to_exclusive
    GROUP BY e.account_id
  ),
  closing_accounts AS (
    SELECT
      account.currency_code,
      account.opening_balance_minor::numeric
        + coalesce(account_ledger.balance_minor, 0) AS closing_balance_minor
    FROM public.financial_accounts AS account
    LEFT JOIN account_ledger ON account_ledger.account_id = account.id
    WHERE account.workspace_id = v_context.workspace_id
      AND account.created_at <= v_snapshot_at
      AND account.opening_at < v_to_exclusive
  ),
  currency_codes AS (
    SELECT currency_code
    FROM public.transactions AS txn
    WHERE txn.workspace_id = v_context.workspace_id
      AND txn.transaction_date >= v_from_at
      AND txn.transaction_date < v_to_exclusive
      AND txn.created_at <= v_snapshot_at
      AND txn.status IN ('posted', 'reversed')
    UNION
    SELECT event.currency_code
    FROM public.debt_credit_events AS event
    WHERE event.workspace_id = v_context.workspace_id
      AND event.transaction_date >= v_from_at
      AND event.transaction_date < v_to_exclusive
      AND event.created_at <= v_snapshot_at
    UNION
    SELECT closing_accounts.currency_code FROM closing_accounts
    UNION
    SELECT v_context.preferred_currency WHERE v_context.preferred_currency IS NOT NULL
  ),
  transaction_totals AS (
    SELECT
      txn.currency_code,
      coalesce(sum(entry.amount_minor) FILTER (
        WHERE txn.transaction_type = 'income'
      ), 0)::numeric AS income_minor,
      coalesce(sum(-entry.amount_minor) FILTER (
        WHERE txn.transaction_type = 'expense'
      ), 0)::numeric AS expense_minor,
      count(DISTINCT txn.id) FILTER (
        WHERE txn.transaction_type = 'income'
      ) AS income_count,
      count(DISTINCT txn.id) FILTER (
        WHERE txn.transaction_type = 'expense'
      ) AS expense_count,
      count(DISTINCT txn.id) FILTER (
        WHERE txn.transaction_type = 'transfer'
      ) AS transfer_count
    FROM public.transactions AS txn
    JOIN public.account_entries AS entry
      ON entry.transaction_id = txn.id
     AND entry.workspace_id = txn.workspace_id
    WHERE txn.workspace_id = v_context.workspace_id
      AND txn.transaction_date >= v_from_at
      AND txn.transaction_date < v_to_exclusive
      AND txn.created_at <= v_snapshot_at
      AND txn.status IN ('posted', 'reversed')
      AND entry.created_at <= v_snapshot_at
      AND txn.transaction_type IN ('income', 'expense', 'transfer')
    GROUP BY txn.currency_code
  ),
  debt_totals AS (
    SELECT
      event.currency_code,
      coalesce(sum(event.principal_minor) FILTER (
        WHERE obligation.record_type = 'debt' AND event.event_type = 'opened'
      ), 0)::numeric AS debt_received_minor,
      coalesce(sum(event.principal_minor) FILTER (
        WHERE obligation.record_type = 'credit' AND event.event_type = 'opened'
      ), 0)::numeric AS credit_given_minor,
      coalesce(sum(event.principal_minor) FILTER (
        WHERE obligation.record_type = 'debt' AND event.event_type = 'repayment'
      ), 0)::numeric AS debt_repaid_minor,
      coalesce(sum(event.principal_minor) FILTER (
        WHERE obligation.record_type = 'credit' AND event.event_type = 'collection'
      ), 0)::numeric AS credit_collected_minor,
      count(*) AS event_count
    FROM public.debt_credit_events AS event
    JOIN public.debt_credit_records AS obligation
      ON obligation.id = event.obligation_id AND obligation.workspace_id = event.workspace_id
    WHERE event.workspace_id = v_context.workspace_id
      AND event.transaction_date >= v_from_at
      AND event.transaction_date < v_to_exclusive
      AND event.created_at <= v_snapshot_at
    GROUP BY event.currency_code
  ),
  outstanding_by_record AS (
    SELECT
      obligation.currency_code,
      obligation.record_type,
      coalesce(latest_event.balance_after_minor, obligation.original_principal_minor)::numeric
        AS outstanding_minor
    FROM public.debt_credit_records AS obligation
    LEFT JOIN LATERAL (
      SELECT event.balance_after_minor
      FROM public.debt_credit_events AS event
      WHERE event.workspace_id = obligation.workspace_id
        AND event.obligation_id = obligation.id
        AND event.transaction_date < v_to_exclusive
        AND event.created_at <= v_snapshot_at
      ORDER BY event.transaction_date DESC, event.created_at DESC, event.id DESC
      LIMIT 1
    ) AS latest_event ON true
    WHERE obligation.workspace_id = v_context.workspace_id
      AND obligation.created_at <= v_snapshot_at
      AND obligation.opened_on <= v_through_date
  ),
  outstanding_totals AS (
    SELECT
      currency_code,
      coalesce(sum(outstanding_minor) FILTER (WHERE record_type = 'debt'), 0)::numeric
        AS outstanding_debt_minor,
      coalesce(sum(outstanding_minor) FILTER (WHERE record_type = 'credit'), 0)::numeric
        AS outstanding_credit_minor
    FROM outstanding_by_record
    GROUP BY currency_code
  ),
  closing_totals AS (
    SELECT currency_code, sum(closing_balance_minor)::numeric AS closing_balance_minor
    FROM closing_accounts
    GROUP BY currency_code
  )
  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'currency_code', codes.currency_code,
        'income_minor', coalesce(transactions.income_minor, 0)::text,
        'income_count', coalesce(transactions.income_count, 0),
        'expense_minor', coalesce(transactions.expense_minor, 0)::text,
        'expense_count', coalesce(transactions.expense_count, 0),
        'debt_received_minor', coalesce(debts.debt_received_minor, 0)::text,
        'credit_given_minor', coalesce(debts.credit_given_minor, 0)::text,
        'debt_repaid_minor', coalesce(debts.debt_repaid_minor, 0)::text,
        'credit_collected_minor', coalesce(debts.credit_collected_minor, 0)::text,
        'net_cash_flow_minor',
          (coalesce(transactions.income_minor, 0) - coalesce(transactions.expense_minor, 0))::text,
        'outstanding_debt_minor', coalesce(outstanding.outstanding_debt_minor, 0)::text,
        'outstanding_credit_minor', coalesce(outstanding.outstanding_credit_minor, 0)::text,
        'closing_balance_minor', coalesce(closing.closing_balance_minor, 0)::text,
        'transfer_count', coalesce(transactions.transfer_count, 0),
        'has_activity',
          (coalesce(transactions.income_count, 0)
           + coalesce(transactions.expense_count, 0)
           + coalesce(transactions.transfer_count, 0)
           + coalesce(debts.event_count, 0)) > 0
      )
      ORDER BY codes.currency_code
    ),
    '[]'::jsonb
  )
  INTO v_currencies
  FROM currency_codes AS codes
  LEFT JOIN transaction_totals AS transactions USING (currency_code)
  LEFT JOIN debt_totals AS debts USING (currency_code)
  LEFT JOIN outstanding_totals AS outstanding USING (currency_code)
  LEFT JOIN closing_totals AS closing USING (currency_code);

  RETURN jsonb_build_object(
    'period', p_period,
    'timezone', v_timezone,
    'from_date', v_from_date,
    'through_date', v_through_date,
    'from_at', v_from_at,
    'to_exclusive', v_to_exclusive,
    'snapshot_at', v_snapshot_at,
    'total_records', v_total_records,
    'has_more', v_total_records > p_offset + p_limit,
    'records', v_records,
    'currencies', v_currencies,
    'accounts', v_accounts
  );
END;
$$;

REVOKE ALL ON FUNCTION public.bot_get_financial_activity(bigint, text, date, integer, integer, timestamptz)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bot_get_financial_activity(bigint, text, date, integer, integer, timestamptz)
  TO service_role;
