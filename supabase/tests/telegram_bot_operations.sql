BEGIN;

INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES ('91000000-0000-0000-0000-000000000001', 'bot-test@example.test', '{}'::jsonb),
       ('91000000-0000-0000-0000-000000000002', 'bot-test-other@example.test', '{}'::jsonb);

INSERT INTO public.profiles (id, full_name)
VALUES ('91000000-0000-0000-0000-000000000001', 'Bot integration test'),
       ('91000000-0000-0000-0000-000000000002', 'Other bot integration test');

INSERT INTO public.workspaces (id, name, workspace_type, created_by, timezone)
VALUES ('92000000-0000-0000-0000-000000000001', 'Bot integration workspace', 'personal', '91000000-0000-0000-0000-000000000001', 'Asia/Dhaka'),
       ('92000000-0000-0000-0000-000000000002', 'Other bot integration workspace', 'personal', '91000000-0000-0000-0000-000000000002', 'Asia/Dhaka');

INSERT INTO public.workspace_members (workspace_id, user_id, role, status, joined_at, created_by)
VALUES ('92000000-0000-0000-0000-000000000001', '91000000-0000-0000-0000-000000000001', 'owner', 'active', now(), '91000000-0000-0000-0000-000000000001'),
       ('92000000-0000-0000-0000-000000000002', '91000000-0000-0000-0000-000000000002', 'owner', 'active', now(), '91000000-0000-0000-0000-000000000002');

INSERT INTO public.user_settings (user_id, preferred_currency, timezone)
VALUES ('91000000-0000-0000-0000-000000000001', 'BDT', 'Asia/Dhaka'),
       ('91000000-0000-0000-0000-000000000002', 'BDT', 'Asia/Dhaka');

INSERT INTO public.financial_accounts
  (id, workspace_id, name, account_type, account_class, currency_code, opening_at)
VALUES ('93000000-0000-0000-0000-000000000001', '92000000-0000-0000-0000-000000000001',
        'Bot test cash', 'cash', 'asset', 'BDT', TIMESTAMPTZ '2020-01-01 00:00:00+00');
INSERT INTO public.financial_accounts
  (id, workspace_id, name, account_type, account_class, currency_code, opening_at, is_active)
VALUES ('93000000-0000-0000-0000-000000000002', '92000000-0000-0000-0000-000000000001',
        'Bot test bank', 'bank', 'asset', 'BDT', TIMESTAMPTZ '2020-01-01 00:00:00+00', false);

INSERT INTO public.telegram_pairing_tokens (user_id, token_hash, expires_at)
VALUES ('91000000-0000-0000-0000-000000000001', repeat('a', 64), now() + interval '10 minutes'),
       ('91000000-0000-0000-0000-000000000002', repeat('b', 64), now() + interval '10 minutes');

SET LOCAL ROLE service_role;

DO $$
DECLARE
  v_user_id uuid := '91000000-0000-0000-0000-000000000001';
  v_account_id uuid := '93000000-0000-0000-0000-000000000001';
  v_telegram_user_id bigint := 9100000001;
  v_nonce uuid := '94000000-0000-0000-0000-000000000001';
  v_token_hash text := repeat('a', 64);
  v_pair_user_id uuid;
  v_result jsonb;
  v_duplicate jsonb;
  v_categories jsonb;
  v_summary jsonb;
  v_transaction_id uuid;
  v_income_transaction_id uuid;
  v_income_result jsonb;
  v_workspace_id uuid := '92000000-0000-0000-0000-000000000001';
  v_transaction_date date := timezone('Asia/Dhaka', now())::date;
  v_unlinked_rejected boolean := false;
  v_duplicate_conflict boolean := false;
  v_transaction_count integer;
  v_entry_count integer;
  v_other_summary jsonb;
  v_activity jsonb;
  v_activity_page jsonb;
  v_next_page jsonb;
  v_month_activity jsonb;
  v_empty_activity jsonb;
  v_debt_result jsonb;
  v_debt_settlement jsonb;
  v_credit_result jsonb;
  v_credit_settlement jsonb;
  v_debt_id uuid;
  v_credit_id uuid;
  v_transfer_id uuid;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', v_user_id::text, true);

  IF NOT public.consume_bot_request_nonce(v_nonce, now()) THEN
    RAISE EXCEPTION 'A fresh bot nonce was rejected';
  END IF;
  IF public.consume_bot_request_nonce(v_nonce, now()) THEN
    RAISE EXCEPTION 'A replayed bot nonce was accepted';
  END IF;
  IF public.consume_bot_request_nonce(
    '94000000-0000-0000-0000-000000000002', now() - interval '6 minutes'
  ) THEN
    RAISE EXCEPTION 'An expired bot nonce timestamp was accepted';
  END IF;
  IF public.consume_bot_request_nonce(
    '94000000-0000-0000-0000-000000000003', now() + interval '31 seconds'
  ) THEN
    RAISE EXCEPTION 'A future bot nonce timestamp was accepted';
  END IF;

  v_pair_user_id := public.consume_telegram_pairing(
    v_token_hash, v_telegram_user_id, 'bot_test', 'Bot', 'Test'
  );
  IF v_pair_user_id <> v_user_id THEN
    RAISE EXCEPTION 'Pairing returned the wrong user';
  END IF;
  IF public.consume_telegram_pairing(
    repeat('b', 64), v_telegram_user_id + 1, 'other_bot_test', 'Other', 'Test'
  ) <> '91000000-0000-0000-0000-000000000002'::uuid THEN
    RAISE EXCEPTION 'Second identity pairing returned the wrong user';
  END IF;

  v_categories := public.bot_get_transaction_categories(v_telegram_user_id, 'expense');
  IF NOT v_categories->'categories' @> '["Food"]'::jsonb
     OR v_categories->>'currency_code' <> 'BDT' THEN
    RAISE EXCEPTION 'Default expense categories or workspace currency were not returned';
  END IF;

  v_result := public.bot_post_income_expense(
    v_telegram_user_id, 'expense', 250, 'Food', 'Lunch',
    v_transaction_date, 'tg:9100000001:1'
  );
  v_transaction_id := (v_result->>'transaction_id')::uuid;
  IF v_result->>'currency_code' <> 'BDT'
     OR (v_result->>'amount_minor')::bigint <> 25000
     OR v_result->>'duplicate' <> 'false' THEN
    RAISE EXCEPTION 'Expense result did not return expected minor units';
  END IF;

  v_duplicate := public.bot_post_income_expense(
    v_telegram_user_id, 'expense', 250, 'Food', 'Lunch',
    v_transaction_date, 'tg:9100000001:1'
  );
  IF (v_duplicate->>'transaction_id')::uuid <> v_transaction_id
     OR v_duplicate->>'duplicate' <> 'true' THEN
    RAISE EXCEPTION 'Replayed Telegram transaction was not idempotent';
  END IF;

  BEGIN
    PERFORM public.bot_post_income_expense(
      v_telegram_user_id, 'expense', 251, 'Food', 'Lunch',
      v_transaction_date, 'tg:9100000001:1'
    );
  EXCEPTION WHEN unique_violation THEN
    v_duplicate_conflict := true;
  END;
  IF NOT v_duplicate_conflict THEN
    RAISE EXCEPTION 'A reused Telegram transaction key with a different amount was accepted';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.transactions
    WHERE id = v_transaction_id AND workspace_id = v_workspace_id AND source = 'telegram'
      AND created_by = v_user_id AND transaction_type = 'expense' AND amount_minor = 25000
      AND currency_code = 'BDT' AND status = 'posted'
      AND idempotency_key = 'tg:9100000001:1'
      AND transaction_date = (
        v_transaction_date::timestamp AT TIME ZONE 'Asia/Dhaka'
      )
  ) OR NOT EXISTS (
    SELECT 1 FROM public.account_entries
    WHERE transaction_id = v_transaction_id AND account_id = v_account_id
      AND amount_minor = -25000 AND currency_code = 'BDT'
  ) THEN
    RAISE EXCEPTION 'Telegram expense did not create its transaction and ledger entry';
  END IF;
  SELECT count(*) INTO v_transaction_count
  FROM public.transactions
  WHERE workspace_id = v_workspace_id AND source = 'telegram'
    AND idempotency_key = 'tg:9100000001:1';
  SELECT count(*) INTO v_entry_count
  FROM public.account_entries
  WHERE transaction_id = v_transaction_id;
  IF v_transaction_count <> 1 OR v_entry_count <> 1 THEN
    RAISE EXCEPTION 'A repeated or rejected transaction created duplicate financial effects';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.transactions AS t
    JOIN public.workspace_members AS wm
      ON wm.workspace_id = t.workspace_id
     AND wm.user_id = v_user_id
     AND wm.status = 'active'
    WHERE t.id = v_transaction_id
      AND t.workspace_id = v_workspace_id
      AND t.status = 'posted'
  ) THEN
    RAISE EXCEPTION 'The webapp workspace query could not retrieve the Telegram transaction';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.transaction_splits AS s
    JOIN public.categories AS c ON c.id = s.category_id AND c.workspace_id = s.workspace_id
    WHERE s.transaction_id = v_transaction_id AND c.name = 'Food' AND s.amount_minor = 25000
  ) THEN
    RAISE EXCEPTION 'Telegram transaction category was not recorded in the ledger';
  END IF;

  v_categories := public.bot_get_transaction_categories(v_telegram_user_id, 'income');
  IF NOT v_categories->'categories' @> '["Salary"]'::jsonb THEN
    RAISE EXCEPTION 'Default income categories were not returned';
  END IF;

  v_income_result := public.bot_post_income_expense(
    v_telegram_user_id, 'income', 5000, 'Salary', 'Monthly pay',
    v_transaction_date, 'tg:9100000001:income-1'
  );
  v_income_transaction_id := (v_income_result->>'transaction_id')::uuid;
  IF (v_income_result->>'amount_minor')::bigint <> 500000
     OR v_income_result->>'duplicate' <> 'false'
     OR NOT EXISTS (
       SELECT 1 FROM public.account_entries
       WHERE transaction_id = v_income_transaction_id
         AND account_id = v_account_id AND amount_minor = 500000 AND currency_code = 'BDT'
     ) THEN
    RAISE EXCEPTION 'Telegram income did not create its expected transaction and ledger entry';
  END IF;

  BEGIN
    PERFORM public.bot_post_income_expense(
      v_telegram_user_id, 'expense', 250, 'Salary', 'Wrong type',
      v_transaction_date, 'tg:9100000001:invalid-category'
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_unlinked_rejected := true;
  END;
  IF NOT v_unlinked_rejected THEN
    RAISE EXCEPTION 'A category of the wrong transaction type was accepted';
  END IF;

  v_unlinked_rejected := false;
  BEGIN
    PERFORM public.bot_post_income_expense(
      v_telegram_user_id, 'expense', 0, 'Food', 'Zero amount',
      v_transaction_date, 'tg:9100000001:zero'
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_unlinked_rejected := true;
  END;
  IF NOT v_unlinked_rejected THEN
    RAISE EXCEPTION 'A zero transaction amount was accepted';
  END IF;

  v_unlinked_rejected := false;
  BEGIN
    PERFORM public.bot_post_income_expense(
      v_telegram_user_id, 'expense', -1, 'Food', 'Negative amount',
      v_transaction_date, 'tg:9100000001:negative'
    );
  EXCEPTION WHEN SQLSTATE '22023' THEN
    v_unlinked_rejected := true;
  END;
  IF NOT v_unlinked_rejected THEN
    RAISE EXCEPTION 'A negative transaction amount was accepted';
  END IF;

  v_unlinked_rejected := false;
  BEGIN
    PERFORM public.bot_post_income_expense(
      v_telegram_user_id + 2, 'expense', 250, 'Food', 'Unlinked identity',
      v_transaction_date, 'tg:9100000003:1'
    );
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_unlinked_rejected := true;
  END;
  IF NOT v_unlinked_rejected THEN
    RAISE EXCEPTION 'An unlinked Telegram identity was allowed to post';
  END IF;

  v_other_summary := public.bot_get_financial_summary(v_telegram_user_id + 1, 'today');
  IF v_other_summary->>'has_activity' <> 'false'
     OR (v_other_summary->'currencies'->0->>'income_minor')::numeric <> 0
     OR (v_other_summary->'currencies'->0->>'expense_minor')::numeric <> 0 THEN
    RAISE EXCEPTION 'A linked user could read another workspace transaction';
  END IF;

  v_summary := public.bot_get_financial_summary(v_telegram_user_id, 'today');
  IF v_summary->>'period' <> 'today'
     OR jsonb_array_length(v_summary->'currencies') <> 1
     OR v_summary->'currencies'->0->>'currency_code' <> 'BDT'
     OR (v_summary->'currencies'->0->>'expense_minor')::numeric <> 25000
     OR (v_summary->'currencies'->0->>'expense_count')::bigint <> 1
     OR (v_summary->'currencies'->0->>'income_minor')::numeric <> 500000
     OR (v_summary->'currencies'->0->>'income_count')::bigint <> 1 THEN
    RAISE EXCEPTION 'Today summary did not include both Telegram transactions';
  END IF;

  v_debt_result := public.bot_create_debt_credit(
    v_telegram_user_id, 'debt', 'Debt test person', 400, 'Borrowed test funds',
    v_transaction_date, NULL, '95000000-0000-4000-8000-000000000001'
  );
  v_debt_id := (v_debt_result->>'id')::uuid;
  v_debt_settlement := public.bot_settle_debt_credit(
    v_telegram_user_id, v_debt_id, 100, 10, 5, v_transaction_date,
    '95000000-0000-4000-8000-000000000002'
  );
  v_credit_result := public.bot_create_debt_credit(
    v_telegram_user_id, 'credit', 'Credit test person', 200, 'Lent test funds',
    v_transaction_date, NULL, '95000000-0000-4000-8000-000000000003'
  );
  v_credit_id := (v_credit_result->>'id')::uuid;
  v_credit_settlement := public.bot_settle_debt_credit(
    v_telegram_user_id, v_credit_id, 50, 3, 1, v_transaction_date,
    '95000000-0000-4000-8000-000000000004'
  );

  v_activity := public.bot_get_financial_activity(
    v_telegram_user_id, 'today', NULL, 0, 250, NULL
  );
  IF v_activity->>'timezone' <> 'Asia/Dhaka'
     OR (v_activity->>'total_records')::integer <> 10
     OR v_activity->>'has_more' <> 'false'
     OR (v_activity->'currencies'->0->>'income_minor')::numeric <> 500400
     OR (v_activity->'currencies'->0->>'expense_minor')::numeric <> 26500
     OR (v_activity->'currencies'->0->>'debt_received_minor')::numeric <> 40000
     OR (v_activity->'currencies'->0->>'credit_given_minor')::numeric <> 20000
     OR (v_activity->'currencies'->0->>'debt_repaid_minor')::numeric <> 10000
     OR (v_activity->'currencies'->0->>'credit_collected_minor')::numeric <> 5000
     OR (v_activity->'currencies'->0->>'net_cash_flow_minor')::numeric <> 473900
     OR (v_activity->'currencies'->0->>'closing_balance_minor')::numeric <> 473900
     OR NOT v_activity->'records' @> '[{"type":"debt_received"},{"type":"debt_repaid"},{"type":"credit_given"},{"type":"credit_collected"}]'::jsonb
     OR EXISTS (
       SELECT 1
       FROM jsonb_array_elements(v_activity->'records') AS item
       WHERE item->>'type' = 'transfer'
     ) THEN
    RAISE EXCEPTION 'Detailed activity did not reconcile with debt, credit, ledger, and cash-flow totals';
  END IF;

  v_activity_page := public.bot_get_financial_activity(
    v_telegram_user_id, 'today', NULL, 0, 1, NULL
  );
  v_next_page := public.bot_get_financial_activity(
    v_telegram_user_id,
    'today',
    NULL,
    1,
    1,
    (v_activity_page->>'snapshot_at')::timestamptz
  );
  IF v_activity_page->>'has_more' <> 'true'
     OR (v_activity_page->>'total_records')::integer <> 10
     OR jsonb_array_length(v_activity_page->'records') <> 1
     OR jsonb_array_length(v_next_page->'records') <> 1
     OR v_activity_page->'records'->0->>'record_id'
       = v_next_page->'records'->0->>'record_id' THEN
    RAISE EXCEPTION 'Stable financial activity pagination repeated or omitted its first row';
  END IF;

  v_month_activity := public.bot_get_financial_activity(
    v_telegram_user_id,
    'month',
    date_trunc('month', v_transaction_date)::date,
    0,
    250,
    NULL
  );
  IF (v_month_activity->>'total_records')::integer <> 10
     OR v_month_activity->>'from_date' <> date_trunc('month', v_transaction_date)::date::text
     OR v_month_activity->>'through_date' <>
       (date_trunc('month', v_transaction_date) + interval '1 month' - interval '1 day')::date::text THEN
    RAISE EXCEPTION 'Monthly activity did not use the requested local calendar month';
  END IF;

  v_empty_activity := public.bot_get_financial_activity(
    v_telegram_user_id, 'month', DATE '2000-01-01', 0, 250, NULL
  );
  IF (v_empty_activity->>'total_records')::integer <> 0
     OR jsonb_array_length(v_empty_activity->'records') <> 0
     OR (v_empty_activity->'currencies'->0->>'income_minor')::numeric <> 0 THEN
    RAISE EXCEPTION 'An empty historical month was not reported as zero activity';
  END IF;

  v_empty_activity := public.bot_get_financial_activity(
    v_telegram_user_id + 1, 'today', NULL, 0, 250, NULL
  );
  IF (v_empty_activity->>'total_records')::integer <> 0
     OR jsonb_array_length(v_empty_activity->'records') <> 0 THEN
    RAISE EXCEPTION 'Financial activity exposed records from another workspace';
  END IF;

  UPDATE public.financial_accounts SET is_active = true
  WHERE id = '93000000-0000-0000-0000-000000000002';
  v_transfer_id := public.post_transfer(
    v_workspace_id,
    v_account_id,
    '93000000-0000-0000-0000-000000000002',
    10000,
    now(),
    'Own account transfer',
    'web:activity-report-transfer'
  );
  v_activity := public.bot_get_financial_activity(
    v_telegram_user_id, 'today', NULL, 0, 250, NULL
  );
  IF (v_activity->'currencies'->0->>'income_minor')::numeric <> 500400
     OR (v_activity->'currencies'->0->>'expense_minor')::numeric <> 26500
     OR (v_activity->'currencies'->0->>'net_cash_flow_minor')::numeric <> 473900
     OR (v_activity->'currencies'->0->>'transfer_count')::integer <> 1
     OR NOT v_activity->'records' @> jsonb_build_array(
       jsonb_build_object('record_id', v_transfer_id::text, 'type', 'transfer')
     ) THEN
    RAISE EXCEPTION 'An own-account transfer changed income/expense cash-flow totals or was hidden';
  END IF;
END;
$$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claim.sub',
  '91000000-0000-0000-0000-000000000001',
  true
);

DO $$
DECLARE
  v_transaction_id uuid;
BEGIN
  v_transaction_id := public.post_income_expense(
    '92000000-0000-0000-0000-000000000001',
    '93000000-0000-0000-0000-000000000001',
    'income',
    1234,
    'BDT',
    now(),
    'Web-created integration test',
    NULL,
    'web:telegram-visibility-test',
    '[]'::jsonb,
    NULL
  );
  IF NOT EXISTS (
    SELECT 1
    FROM public.transactions
    WHERE id = v_transaction_id
      AND workspace_id = '92000000-0000-0000-0000-000000000001'
      AND created_by = '91000000-0000-0000-0000-000000000001'
      AND source = 'web'
  ) THEN
    RAISE EXCEPTION 'Web transaction was not recorded under its authenticated user and workspace';
  END IF;
END;
$$;

RESET ROLE;
SET LOCAL ROLE service_role;

DO $$
DECLARE
  v_summary jsonb;
BEGIN
  v_summary := public.bot_get_financial_summary(9100000001, 'today');
  IF v_summary->'currencies'->0->>'currency_code' <> 'BDT'
     OR (v_summary->'currencies'->0->>'income_minor')::numeric <> 501234
     OR (v_summary->'currencies'->0->>'income_count')::bigint <> 2 THEN
    RAISE EXCEPTION 'Telegram summary did not include the web-created transaction for the same user';
  END IF;
END;
$$;

RESET ROLE;
ROLLBACK;
