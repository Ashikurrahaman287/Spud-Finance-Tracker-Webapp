BEGIN;

INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES ('95000000-0000-4000-8000-000000000001', 'debt-test@example.test', '{}'::jsonb),
       ('95000000-0000-4000-8000-000000000002', 'credit-other@example.test', '{}'::jsonb);

INSERT INTO public.profiles (id, full_name)
VALUES ('95000000-0000-4000-8000-000000000001', 'Debt test user'),
       ('95000000-0000-4000-8000-000000000002', 'Other workspace user');

INSERT INTO public.workspaces (id, name, workspace_type, created_by, timezone)
VALUES ('96000000-0000-4000-8000-000000000001', 'Debt test workspace', 'personal', '95000000-0000-4000-8000-000000000001', 'Asia/Dhaka'),
       ('96000000-0000-4000-8000-000000000002', 'Other workspace', 'personal', '95000000-0000-4000-8000-000000000002', 'Asia/Dhaka');

INSERT INTO public.workspace_members (workspace_id, user_id, role, status, joined_at, created_by)
VALUES ('96000000-0000-4000-8000-000000000001', '95000000-0000-4000-8000-000000000001', 'owner', 'active', now(), '95000000-0000-4000-8000-000000000001'),
       ('96000000-0000-4000-8000-000000000002', '95000000-0000-4000-8000-000000000002', 'owner', 'active', now(), '95000000-0000-4000-8000-000000000002');

INSERT INTO public.user_settings (user_id, preferred_currency, timezone)
VALUES ('95000000-0000-4000-8000-000000000001', 'BDT', 'Asia/Dhaka'),
       ('95000000-0000-4000-8000-000000000002', 'BDT', 'Asia/Dhaka');

INSERT INTO public.financial_accounts (
  id, workspace_id, name, account_type, account_class, currency_code, opening_at
)
VALUES (
  '97000000-0000-4000-8000-000000000001',
  '96000000-0000-4000-8000-000000000001',
  'Test cash', 'cash', 'asset', 'BDT',
  ((timezone('Asia/Dhaka', now())::date - 2)::timestamp AT TIME ZONE 'Asia/Dhaka')
);

INSERT INTO public.telegram_accounts (user_id, telegram_user_id, status)
VALUES ('95000000-0000-4000-8000-000000000001', 9500000001, 'active'),
       ('95000000-0000-4000-8000-000000000002', 9500000002, 'active');

SET LOCAL ROLE service_role;

DO $$
DECLARE
  v_telegram_user_id bigint := 9500000001;
  v_other_telegram_user_id bigint := 9500000002;
  v_workspace_id uuid := '96000000-0000-4000-8000-000000000001';
  v_cash_account_id uuid := '97000000-0000-4000-8000-000000000001';
  v_today date := timezone('Asia/Dhaka', now())::date;
  v_opened_on date := timezone('Asia/Dhaka', now())::date - 1;
  v_debt_id uuid;
  v_credit_id uuid;
  v_debt_counterparty_account_id uuid;
  v_result jsonb;
  v_duplicate jsonb;
  v_summary jsonb;
  v_list jsonb;
  v_unexpected_success boolean;
BEGIN
  v_result := public.bot_create_debt_credit(
    v_telegram_user_id, 'debt', 'Mina', 1000, 'Borrowed for repairs',
    v_opened_on, v_today + 15, 'a0000000-0000-4000-8000-000000000001'
  );
  v_debt_id := (v_result->>'id')::uuid;
  IF (v_result->>'balance_minor')::bigint <> 100000
     OR v_result->>'status' <> 'outstanding'
     OR v_result->>'duplicate' <> 'false' THEN
    RAISE EXCEPTION 'Debt creation returned an incorrect balance or status';
  END IF;

  v_duplicate := public.bot_create_debt_credit(
    v_telegram_user_id, 'debt', 'Mina', 1000, 'Borrowed for repairs',
    v_opened_on, v_today + 15, 'a0000000-0000-4000-8000-000000000001'
  );
  IF (v_duplicate->>'id')::uuid <> v_debt_id OR v_duplicate->>'duplicate' <> 'true' THEN
    RAISE EXCEPTION 'Duplicate debt creation was not idempotent';
  END IF;

  v_result := public.bot_create_debt_credit(
    v_telegram_user_id, 'credit', 'Rafi', 800, 'Lent for books',
    v_opened_on, NULL, 'a0000000-0000-4000-8000-000000000002'
  );
  v_credit_id := (v_result->>'id')::uuid;
  IF (v_result->>'balance_minor')::bigint <> 80000
     OR v_result->>'status' <> 'outstanding' THEN
    RAISE EXCEPTION 'Credit creation returned an incorrect balance or status';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.debt_credit_records AS r
    JOIN public.financial_accounts AS a ON a.id = r.counterparty_account_id
    WHERE r.id = v_debt_id AND r.workspace_id = v_workspace_id
      AND a.account_type = 'liability' AND a.account_class = 'liability' AND NOT a.is_active
  ) OR NOT EXISTS (
    SELECT 1
    FROM public.debt_credit_records AS r
    JOIN public.financial_accounts AS a ON a.id = r.counterparty_account_id
    WHERE r.id = v_credit_id AND r.workspace_id = v_workspace_id
      AND a.account_type = 'other_asset' AND a.account_class = 'asset' AND NOT a.is_active
  ) THEN
    RAISE EXCEPTION 'Debt and credit counterpart ledger accounts were not created correctly';
  END IF;

  SELECT counterparty_account_id INTO v_debt_counterparty_account_id
  FROM public.debt_credit_records WHERE id = v_debt_id;
  v_unexpected_success := false;
  BEGIN
    UPDATE public.financial_accounts SET is_active = true
    WHERE id = v_debt_counterparty_account_id;
    v_unexpected_success := true;
  EXCEPTION WHEN SQLSTATE '42501' THEN
    NULL;
  END;
  IF v_unexpected_success THEN
    RAISE EXCEPTION 'A system-managed debt account was activated';
  END IF;

  UPDATE public.financial_accounts SET is_active = false
  WHERE id = v_cash_account_id;
  v_unexpected_success := false;
  BEGIN
    PERFORM public.bot_settle_debt_credit(
      v_telegram_user_id, v_debt_id, 1, 0, 0, v_today,
      'a0000000-0000-4000-8000-000000000013'
    );
    v_unexpected_success := true;
  EXCEPTION WHEN SQLSTATE 'P0002' THEN
    NULL;
  END;
  UPDATE public.financial_accounts SET is_active = true
  WHERE id = v_cash_account_id;
  IF v_unexpected_success
     OR EXISTS (
       SELECT 1 FROM public.debt_credit_events
       WHERE idempotency_key = 'a0000000-0000-4000-8000-000000000013'
     ) THEN
    RAISE EXCEPTION 'Settlement with an inactive cash account was not rejected atomically';
  END IF;

  IF (SELECT count(*) FROM public.transactions
      WHERE source = 'telegram' AND transaction_type IN ('income', 'expense')) <> 0
     OR (SELECT count(*) FROM public.account_entries
      WHERE account_id = v_cash_account_id) <> 2
     OR NOT EXISTS (
       SELECT 1 FROM public.account_entries AS e
       JOIN public.transactions AS t ON t.id = e.transaction_id
       WHERE t.transaction_type = 'transfer' AND t.amount_minor = 100000
         AND e.account_id = v_cash_account_id AND e.amount_minor = 100000
     ) OR NOT EXISTS (
       SELECT 1 FROM public.account_entries AS e
       JOIN public.transactions AS t ON t.id = e.transaction_id
       WHERE t.transaction_type = 'transfer' AND t.amount_minor = 80000
         AND e.account_id = v_cash_account_id AND e.amount_minor = -80000
     ) THEN
    RAISE EXCEPTION 'Borrowed or lent principal was not recorded only as a balanced transfer';
  END IF;

  v_result := public.bot_settle_debt_credit(
    v_telegram_user_id, v_debt_id, 400, 25, 10, v_today,
    'a0000000-0000-4000-8000-000000000003'
  );
  IF (v_result->>'balance_minor')::bigint <> 60000
     OR v_result->>'status' <> 'partially_settled' THEN
    RAISE EXCEPTION 'Partial debt repayment returned an incorrect balance';
  END IF;
  v_duplicate := public.bot_settle_debt_credit(
    v_telegram_user_id, v_debt_id, 400, 25, 10, v_today,
    'a0000000-0000-4000-8000-000000000003'
  );
  IF v_duplicate->>'duplicate' <> 'true'
     OR (SELECT count(*) FROM public.debt_credit_events
         WHERE idempotency_key = 'a0000000-0000-4000-8000-000000000003') <> 1 THEN
    RAISE EXCEPTION 'Duplicate repayment created a second event';
  END IF;

  v_unexpected_success := false;
  BEGIN
    PERFORM public.bot_settle_debt_credit(
      v_telegram_user_id, v_debt_id, 600.01, 0, 0, v_today,
      'a0000000-0000-4000-8000-000000000012'
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_unexpected_success := true;
  END;
  IF NOT v_unexpected_success THEN
    RAISE EXCEPTION 'Repayment above the outstanding principal was accepted';
  END IF;

  v_result := public.bot_settle_debt_credit(
    v_telegram_user_id, v_debt_id, 600, 0, 0, v_today,
    'a0000000-0000-4000-8000-000000000004'
  );
  IF (v_result->>'balance_minor')::bigint <> 0 OR v_result->>'status' <> 'settled' THEN
    RAISE EXCEPTION 'Full debt repayment did not settle the debt';
  END IF;

  v_result := public.bot_settle_debt_credit(
    v_telegram_user_id, v_credit_id, 300, 15, 5, v_today,
    'a0000000-0000-4000-8000-000000000005'
  );
  IF (v_result->>'balance_minor')::bigint <> 50000
     OR v_result->>'status' <> 'partially_settled' THEN
    RAISE EXCEPTION 'Partial credit collection returned an incorrect balance';
  END IF;

  v_result := public.bot_settle_debt_credit(
    v_telegram_user_id, v_credit_id, 500, 0, 0, v_today,
    'a0000000-0000-4000-8000-000000000006'
  );
  IF (v_result->>'balance_minor')::bigint <> 0 OR v_result->>'status' <> 'settled' THEN
    RAISE EXCEPTION 'Full credit collection did not settle the credit';
  END IF;

  IF (SELECT count(*) FROM public.debt_credit_events WHERE obligation_id = v_debt_id) <> 3
     OR (SELECT count(*) FROM public.debt_credit_events WHERE obligation_id = v_credit_id) <> 3 THEN
    RAISE EXCEPTION 'Repayment or collection history is incomplete';
  END IF;

  IF (SELECT count(*) FROM public.transactions
      WHERE source = 'telegram' AND transaction_type = 'expense') <> 2
     OR (SELECT sum(amount_minor) FROM public.transactions
         WHERE source = 'telegram' AND transaction_type = 'expense') <> 3500
     OR (SELECT count(*) FROM public.transactions
         WHERE source = 'telegram' AND transaction_type = 'income') <> 2
     OR (SELECT sum(amount_minor) FROM public.transactions
         WHERE source = 'telegram' AND transaction_type = 'income') <> 2000 THEN
    RAISE EXCEPTION 'Interest and fees were not separated into income/expense transactions';
  END IF;

  v_summary := public.bot_get_financial_summary(v_telegram_user_id, 'today');
  IF jsonb_array_length(v_summary->'currencies') <> 1
     OR (v_summary->'currencies'->0->>'expense_minor')::numeric <> 3500
     OR (v_summary->'currencies'->0->>'income_minor')::numeric <> 2000 THEN
    RAISE EXCEPTION 'Principal movements inflated income or expenses';
  END IF;

  v_list := public.bot_get_debt_credit(v_telegram_user_id, 'debt', NULL, false);
  IF jsonb_array_length(v_list->'records') <> 0 THEN
    RAISE EXCEPTION 'Settled debt remained in the outstanding list';
  END IF;
  v_list := public.bot_get_debt_credit(v_telegram_user_id, 'debt', v_debt_id, true);
  IF jsonb_array_length(v_list->'events') <> 3
     OR v_list->'record'->>'status' <> 'settled' THEN
    RAISE EXCEPTION 'Individual debt history or settled detail is unavailable';
  END IF;
  v_list := public.bot_list_debt_credit_history(v_telegram_user_id, 'debt');
  IF NOT EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_list->'records') AS record
    WHERE record->>'id' = v_debt_id::text AND record->>'status' = 'settled'
  ) THEN
    RAISE EXCEPTION 'Settled debt is missing from the all-records history list';
  END IF;
  v_list := public.bot_get_debt_credit(v_other_telegram_user_id, 'debt', NULL, false);
  IF jsonb_array_length(v_list->'records') <> 0 THEN
    RAISE EXCEPTION 'One workspace can read another workspace debt records';
  END IF;

  v_unexpected_success := false;
  BEGIN
    PERFORM public.bot_settle_debt_credit(
      v_telegram_user_id, v_debt_id, 1, 0, 0, v_today,
      'a0000000-0000-4000-8000-000000000007'
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_unexpected_success := true;
  END;
  IF NOT v_unexpected_success THEN
    RAISE EXCEPTION 'A settled debt accepted another repayment';
  END IF;

  v_unexpected_success := false;
  BEGIN
    PERFORM public.bot_create_debt_credit(
      v_telegram_user_id, 'debt', 'Mina', 0, '', v_opened_on, NULL,
      'a0000000-0000-4000-8000-000000000008'
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_unexpected_success := true;
  END;
  IF NOT v_unexpected_success THEN
    RAISE EXCEPTION 'A zero principal was accepted';
  END IF;

  v_unexpected_success := false;
  BEGIN
    PERFORM public.bot_create_debt_credit(
      v_telegram_user_id, 'credit', 'Rafi', -1, '', v_opened_on, NULL,
      'a0000000-0000-4000-8000-000000000009'
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_unexpected_success := true;
  END;
  IF NOT v_unexpected_success THEN
    RAISE EXCEPTION 'A negative principal was accepted';
  END IF;

  v_unexpected_success := false;
  BEGIN
    PERFORM public.bot_settle_debt_credit(
      v_other_telegram_user_id, v_credit_id, 1, 0, 0, v_today,
      'a0000000-0000-4000-8000-000000000010'
    );
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_unexpected_success := true;
  END;
  IF NOT v_unexpected_success THEN
    RAISE EXCEPTION 'Cross-workspace settlement was allowed';
  END IF;

  v_unexpected_success := false;
  BEGIN
    PERFORM public.bot_settle_debt_credit(
      9500000003, v_credit_id, 1, 0, 0, v_today,
      'a0000000-0000-4000-8000-000000000011'
    );
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_unexpected_success := true;
  END;
  IF NOT v_unexpected_success THEN
    RAISE EXCEPTION 'An unlinked Telegram identity was allowed to settle a record';
  END IF;

  IF has_table_privilege('authenticated', 'public.debt_credit_records', 'INSERT')
     OR has_table_privilege('authenticated', 'public.debt_credit_events', 'INSERT')
     OR has_function_privilege('authenticated', 'public.bot_create_debt_credit(bigint,text,text,numeric,text,date,date,uuid)', 'EXECUTE')
     OR has_function_privilege('anon', 'public.bot_settle_debt_credit(bigint,uuid,numeric,numeric,numeric,date,uuid)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.bot_create_debt_credit(bigint,text,text,numeric,text,date,date,uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Debt/credit table or RPC grants are not restricted to the service boundary';
  END IF;
END;
$$;

RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '95000000-0000-4000-8000-000000000001', true);
DO $$
DECLARE
  v_workspace_id uuid := '96000000-0000-4000-8000-000000000001';
  v_today date := timezone('Asia/Dhaka', now())::date;
  v_record_id uuid;
  v_result jsonb;
  v_denied boolean := false;
BEGIN
  v_result := public.web_create_debt_credit(
    v_workspace_id, 'debt', 'Web fixture', 500, 'Cross-platform check',
    v_today, v_today + 5, 'a1000000-0000-4000-8000-000000000001'
  );
  v_record_id := (v_result->>'id')::uuid;
  IF (v_result->>'balance_minor')::bigint <> 50000
     OR v_result->>'status' <> 'outstanding' THEN
    RAISE EXCEPTION 'Authenticated web debt creation returned an incorrect balance';
  END IF;

  IF NOT public.web_edit_debt_credit(
    v_workspace_id, v_record_id, 'Web fixture edited', 'Updated details', v_today + 10
  ) THEN
    RAISE EXCEPTION 'Authenticated web debt edit failed';
  END IF;

  v_result := public.web_settle_debt_credit(
    v_workspace_id, v_record_id, 100, 5, 2, v_today,
    'a1000000-0000-4000-8000-000000000002'
  );
  IF (v_result->>'balance_minor')::bigint <> 40000
     OR (v_result->>'interest_minor')::bigint <> 500
     OR (v_result->>'fees_minor')::bigint <> 200
     OR v_result->>'status' <> 'partially_settled' THEN
    RAISE EXCEPTION 'Authenticated web settlement returned incorrect principal or charges';
  END IF;

  BEGIN
    PERFORM public.web_create_debt_credit(
      '96000000-0000-4000-8000-000000000002', 'debt', 'Foreign workspace', 1,
      '', v_today, NULL, 'a1000000-0000-4000-8000-000000000003'
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 'Authenticated user wrote debt into another workspace';
  END IF;

  IF has_function_privilege('anon', 'public.web_create_debt_credit(uuid,text,text,numeric,text,date,date,uuid)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.web_create_debt_credit(uuid,text,text,numeric,text,date,date,uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Web debt RPC grants are not restricted to authenticated users';
  END IF;
END;
$$;
RESET ROLE;

SET LOCAL ROLE service_role;
DO $$
DECLARE
  v_record_id uuid;
  v_result jsonb;
  v_charge_count bigint;
  v_charge_total bigint;
BEGIN
  SELECT id INTO v_record_id
  FROM public.debt_credit_records
  WHERE workspace_id = '96000000-0000-4000-8000-000000000001'
    AND person_name = 'Web fixture edited';
  v_result := public.bot_get_debt_credit(
    9500000001, 'debt', v_record_id, true
  );
  IF v_result->'record'->>'person_name' <> 'Web fixture edited'
     OR (v_result->'record'->>'outstanding_minor')::bigint <> 40000
     OR jsonb_array_length(v_result->'events') <> 2 THEN
    RAISE EXCEPTION 'Bot read RPC did not return the web-created obligation and settlement';
  END IF;
  SELECT count(*), coalesce(sum(amount_minor), 0)
    INTO v_charge_count, v_charge_total
  FROM public.transactions
  WHERE source = 'web' AND transaction_type = 'expense'
    AND idempotency_key LIKE 'web-ob:a1000000-0000-4000-8000-000000000002:%';
  IF NOT EXISTS (
    SELECT 1 FROM public.debt_credit_records
    WHERE workspace_id = '96000000-0000-4000-8000-000000000001'
      AND person_name = 'Web fixture edited'
      AND outstanding_minor = 40000
      AND status = 'partially_settled'
  ) OR v_charge_count <> 2 OR v_charge_total <> 700 THEN
    RAISE EXCEPTION 'Web debt operation was not stored consistently for bot and reports';
  END IF;
END;
$$;
RESET ROLE;
ROLLBACK;