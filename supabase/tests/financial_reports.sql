BEGIN;

INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES ('98000000-0000-4000-8000-000000000001', 'report-test@example.test', '{}'::jsonb),
  ('98000000-0000-4000-8000-000000000002', 'report-empty@example.test', '{}'::jsonb),
  ('98000000-0000-4000-8000-000000000003', 'report-expense-only@example.test', '{}'::jsonb);

INSERT INTO public.profiles (id, full_name)
VALUES ('98000000-0000-4000-8000-000000000001', 'Report test user'),
  ('98000000-0000-4000-8000-000000000002', 'Empty report user'),
  ('98000000-0000-4000-8000-000000000003', 'Expense-only report user');

INSERT INTO public.workspaces (id, name, workspace_type, created_by, timezone)
VALUES ('99000000-0000-4000-8000-000000000001', 'Report test workspace', 'personal', '98000000-0000-4000-8000-000000000001', 'Asia/Dhaka'),
  ('99000000-0000-4000-8000-000000000002', 'Empty report workspace', 'personal', '98000000-0000-4000-8000-000000000002', 'Asia/Dhaka'),
  ('99000000-0000-4000-8000-000000000003', 'Expense-only report workspace', 'personal', '98000000-0000-4000-8000-000000000003', 'Asia/Dhaka');

INSERT INTO public.workspace_members (workspace_id, user_id, role, status, joined_at, created_by)
VALUES ('99000000-0000-4000-8000-000000000001', '98000000-0000-4000-8000-000000000001', 'owner', 'active', now(), '98000000-0000-4000-8000-000000000001'),
  ('99000000-0000-4000-8000-000000000002', '98000000-0000-4000-8000-000000000002', 'owner', 'active', now(), '98000000-0000-4000-8000-000000000002'),
  ('99000000-0000-4000-8000-000000000003', '98000000-0000-4000-8000-000000000003', 'owner', 'active', now(), '98000000-0000-4000-8000-000000000003');

INSERT INTO public.user_settings (user_id, preferred_currency, timezone)
VALUES ('98000000-0000-4000-8000-000000000001', 'BDT', 'Asia/Dhaka'),
  ('98000000-0000-4000-8000-000000000002', 'BDT', 'Asia/Dhaka'),
  ('98000000-0000-4000-8000-000000000003', 'BDT', 'Asia/Dhaka');

INSERT INTO public.financial_accounts (
  id, workspace_id, name, account_type, account_class, currency_code, opening_at
)
VALUES (
  '9a000000-0000-4000-8000-000000000001',
  '99000000-0000-4000-8000-000000000001',
  'Report test cash', 'cash', 'asset', 'BDT',
  ((timezone('Asia/Dhaka', now())::date - 60)::timestamp AT TIME ZONE 'Asia/Dhaka')
), (
  '9a000000-0000-4000-8000-000000000002',
  '99000000-0000-4000-8000-000000000002',
  'Income-only report cash', 'cash', 'asset', 'BDT',
  ((timezone('Asia/Dhaka', now())::date - 60)::timestamp AT TIME ZONE 'Asia/Dhaka')
), (
  '9a000000-0000-4000-8000-000000000003',
  '99000000-0000-4000-8000-000000000003',
  'Expense-only report cash', 'cash', 'asset', 'BDT',
  ((timezone('Asia/Dhaka', now())::date - 60)::timestamp AT TIME ZONE 'Asia/Dhaka')
);

INSERT INTO public.telegram_accounts (user_id, telegram_user_id, status)
VALUES ('98000000-0000-4000-8000-000000000001', 9800000001, 'active'),
  ('98000000-0000-4000-8000-000000000002', 9800000002, 'active'),
  ('98000000-0000-4000-8000-000000000003', 9800000003, 'active');

DO $$
DECLARE
  v_window record;
BEGIN
  SELECT * INTO v_window
  FROM private.financial_report_window('last7', '2025-01-03', 'Asia/Dhaka');
  IF v_window.from_date <> '2024-12-28'::date
     OR v_window.through_date <> '2025-01-03'::date
     OR v_window.from_at <> ('2024-12-28 00:00:00'::timestamp AT TIME ZONE 'Asia/Dhaka')
     OR v_window.to_exclusive <> ('2025-01-04 00:00:00'::timestamp AT TIME ZONE 'Asia/Dhaka') THEN
    RAISE EXCEPTION 'Month/year report boundary arithmetic is incorrect';
  END IF;

  SELECT * INTO v_window
  FROM private.financial_report_window('today', '2026-01-01', NULL);
  IF v_window.from_at <> '2026-01-01 00:00:00+00'::timestamptz
     OR v_window.to_exclusive <> '2026-01-02 00:00:00+00'::timestamptz THEN
    RAISE EXCEPTION 'Unset workspace timezone did not default to UTC';
  END IF;
END;
$$;

SET LOCAL ROLE service_role;

DO $$
DECLARE
  v_telegram_user_id bigint := 9800000001;
  v_other_telegram_user_id bigint := 9800000002;
  v_expense_only_telegram_user_id bigint := 9800000003;
  v_today date := timezone('Asia/Dhaka', now())::date;
  v_report jsonb;
  v_empty_report jsonb;
    v_large_sequence integer;
  v_result jsonb;
  v_debt_id uuid;
  v_credit_id uuid;
BEGIN
  v_result := public.bot_post_income_expense(
    v_telegram_user_id, 'income', 1000, 'Salary', 'Salary', v_today,
    'b0000000-0000-4000-8000-000000000001'
  );
  PERFORM public.bot_post_income_expense(
    v_telegram_user_id, 'expense', 200, 'Food', 'Groceries', v_today,
    'b0000000-0000-4000-8000-000000000002'
  );
  PERFORM public.bot_post_income_expense(
    v_telegram_user_id, 'expense', 100, 'Bills', 'Utility bill', v_today - 1,
    'b0000000-0000-4000-8000-000000000003'
  );
  PERFORM public.bot_post_income_expense(
    v_telegram_user_id, 'income', 10, 'Freelance', 'Last 7 first day', v_today - 6,
    'b0000000-0000-4000-8000-000000000004'
  );
  PERFORM public.bot_post_income_expense(
    v_telegram_user_id, 'expense', 30, 'Housing', 'Last 30 first day', v_today - 29,
    'b0000000-0000-4000-8000-000000000005'
  );
  PERFORM public.bot_post_income_expense(
    v_telegram_user_id, 'income', 7, 'Freelance', 'Outside last 7 days', v_today - 7,
    'b0000000-0000-4000-8000-000000000006'
  );
  PERFORM public.bot_post_income_expense(
    v_telegram_user_id, 'expense', 6, 'Housing', 'Outside last 30 days', v_today - 30,
    'b0000000-0000-4000-8000-000000000007'
  );
  PERFORM public.bot_post_income_expense(
    v_telegram_user_id, 'expense', 40, 'Shopping', 'Next local day', v_today + 1,
    'b0000000-0000-4000-8000-000000000008'
  );

  v_report := public.bot_get_financial_summary(v_telegram_user_id, 'today');
  IF v_report->>'timezone' <> 'Asia/Dhaka'
     OR (v_report->>'from_date')::date <> v_today
     OR (v_report->>'through_date')::date <> v_today
     OR jsonb_array_length(v_report->'currencies') <> 1
     OR (v_report->'currencies'->0->>'income_minor')::bigint <> 100000
     OR (v_report->'currencies'->0->>'income_count')::bigint <> 1
     OR (v_report->'currencies'->0->>'expense_minor')::bigint <> 20000
     OR (v_report->'currencies'->0->>'expense_count')::bigint <> 1
     OR (v_report->'currencies'->0->>'net_cash_flow_minor')::bigint <> 80000
     OR (v_report->'currencies'->0->'highest_expense'->>'amount_minor')::bigint <> 20000 THEN
    RAISE EXCEPTION 'Today report totals, local date boundaries, or highest expense are incorrect';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_report->'currencies'->0->'income_categories') AS category
    WHERE category->>'category' = 'Salary'
      AND (category->>'amount_minor')::bigint = 100000
      AND (category->>'percentage')::numeric = 100
  ) OR NOT EXISTS (
    SELECT 1 FROM jsonb_array_elements(v_report->'currencies'->0->'expense_categories') AS category
    WHERE category->>'category' = 'Food'
      AND (category->>'amount_minor')::bigint = 20000
      AND (category->>'percentage')::numeric = 100
  ) THEN
    RAISE EXCEPTION 'Dynamic category amounts or percentages are incorrect';
  END IF;

  v_report := public.bot_get_financial_summary(v_telegram_user_id, 'last7');
  IF (v_report->>'from_date')::date <> v_today - 6
     OR (v_report->>'through_date')::date <> v_today
    OR (v_report->'currencies'->0->>'income_minor')::bigint <> 101000
     OR (v_report->'currencies'->0->>'income_count')::bigint <> 2
     OR (v_report->'currencies'->0->>'expense_minor')::bigint <> 30000
     OR (v_report->'currencies'->0->>'expense_count')::bigint <> 2 THEN
    RAISE EXCEPTION 'Last-seven-calendar-days report boundaries are incorrect';
  END IF;

  v_report := public.bot_get_financial_summary(v_telegram_user_id, 'last30');
  IF (v_report->>'from_date')::date <> v_today - 29
     OR (v_report->>'through_date')::date <> v_today
      OR (v_report->'currencies'->0->>'income_minor')::bigint <> 101700
      OR (v_report->'currencies'->0->>'income_count')::bigint <> 3
    OR (v_report->'currencies'->0->>'expense_minor')::bigint <> 33000
     OR (v_report->'currencies'->0->>'expense_count')::bigint <> 3 THEN
    RAISE EXCEPTION 'Last-thirty-calendar-days report boundaries are incorrect';
  END IF;

  v_debt_id := (public.bot_create_debt_credit(
    v_telegram_user_id, 'debt', 'Mina', 500, '', v_today, NULL,
    'b0000000-0000-4000-8000-000000000009'
  )->>'id')::uuid;
  PERFORM public.bot_settle_debt_credit(
    v_telegram_user_id, v_debt_id, 150, 10, 5, v_today,
    'b0000000-0000-4000-8000-000000000010'
  );
  v_credit_id := (public.bot_create_debt_credit(
    v_telegram_user_id, 'credit', 'Rafi', 300, '', v_today, NULL,
    'b0000000-0000-4000-8000-000000000011'
  )->>'id')::uuid;
  PERFORM public.bot_settle_debt_credit(
    v_telegram_user_id, v_credit_id, 50, 7, 2, v_today,
    'b0000000-0000-4000-8000-000000000012'
  );

  v_report := public.bot_get_financial_summary(v_telegram_user_id, 'today');
  IF (v_report->'currencies'->0->>'income_minor')::bigint <> 100900
     OR (v_report->'currencies'->0->>'expense_minor')::bigint <> 21500
     OR (v_report->'currencies'->0->>'net_cash_flow_minor')::bigint <> 79400
     OR (v_report->'currencies'->0->>'outstanding_debt_minor')::bigint <> 35000
     OR (v_report->'currencies'->0->>'outstanding_credit_minor')::bigint <> 25000
     OR (v_report->'currencies'->0->>'borrowed_principal_minor')::bigint <> 50000
     OR (v_report->'currencies'->0->>'repaid_principal_minor')::bigint <> 15000
     OR (v_report->'currencies'->0->>'lent_principal_minor')::bigint <> 30000
     OR (v_report->'currencies'->0->>'collected_principal_minor')::bigint <> 5000 THEN
    RAISE EXCEPTION 'Debt and credit principal was counted as income or expense, or balances are incorrect';
  END IF;

  v_empty_report := public.bot_get_financial_summary(v_other_telegram_user_id, 'today');
  IF v_empty_report->>'has_activity' <> 'false'
     OR jsonb_array_length(v_empty_report->'currencies') <> 1
     OR (v_empty_report->'currencies'->0->>'income_minor')::bigint <> 0
     OR (v_empty_report->'currencies'->0->>'expense_minor')::bigint <> 0
     OR jsonb_array_length(v_empty_report->'currencies'->0->'income_categories') <> 0 THEN
    RAISE EXCEPTION 'Empty report did not return zero totals and empty category groups';
  END IF;

  PERFORM public.bot_post_income_expense(
    v_other_telegram_user_id, 'income', 15, 'Gift', 'Income-only period', v_today,
    'b0000000-0000-4000-8000-000000000013'
  );
  v_empty_report := public.bot_get_financial_summary(v_other_telegram_user_id, 'today');
  IF v_empty_report->>'has_activity' <> 'true'
     OR (v_empty_report->'currencies'->0->>'income_minor')::numeric <> 1500
     OR (v_empty_report->'currencies'->0->>'expense_minor')::numeric <> 0
     OR (v_empty_report->'currencies'->0->>'expense_count')::bigint <> 0 THEN
    RAISE EXCEPTION 'Income-only report returned incorrect totals';
  END IF;

  PERFORM public.bot_post_income_expense(
    v_expense_only_telegram_user_id, 'expense', 12, 'Education', 'Expense-only period', v_today,
    'b0000000-0000-4000-8000-000000000014'
  );
  v_empty_report := public.bot_get_financial_summary(v_expense_only_telegram_user_id, 'today');
  IF v_empty_report->>'has_activity' <> 'true'
     OR (v_empty_report->'currencies'->0->>'income_minor')::numeric <> 0
     OR (v_empty_report->'currencies'->0->>'income_count')::bigint <> 0
     OR (v_empty_report->'currencies'->0->>'expense_minor')::numeric <> 1200 THEN
    RAISE EXCEPTION 'Expense-only report returned incorrect totals';
  END IF;

  FOR v_large_sequence IN 1..1025 LOOP
    PERFORM public.bot_post_income_expense(
      v_telegram_user_id,
      'income',
      90000000000000,
      'Salary',
      'Large history report test',
      v_today,
      'report-large-' || lpad(v_large_sequence::text, 4, '0')
    );
  END LOOP;
  v_report := public.bot_get_financial_summary(v_telegram_user_id, 'today');
  IF v_report->'currencies'->0->>'income_minor'
       <> (1025::numeric * 9000000000000000 + 100900)::text
    OR (v_report->'currencies'->0->>'income_count')::bigint <> 1028
      OR v_report->'currencies'->0->>'net_cash_flow_minor' <> '9225000000000079400' THEN
    RAISE EXCEPTION 'Large-history report totals were rounded or overflowed';
  END IF;
END;
$$;

RESET ROLE;
ROLLBACK;