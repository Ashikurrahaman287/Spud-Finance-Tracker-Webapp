BEGIN;

INSERT INTO auth.users (id, email, email_confirmed_at, raw_user_meta_data, raw_app_meta_data)
VALUES
  ('95000000-0000-4000-8000-000000000001', 'idem-web@example.test', now(), '{}'::jsonb, '{}'::jsonb),
  ('95000000-0000-4000-8000-000000000002', 'idem-bot@example.test', now(), '{}'::jsonb, '{}'::jsonb),
  ('95000000-0000-4000-8000-000000000003', 'idem-other@example.test', now(), '{}'::jsonb, '{}'::jsonb);

INSERT INTO public.profiles (id, full_name)
VALUES
  ('95000000-0000-4000-8000-000000000001', 'Idempotency web fixture'),
  ('95000000-0000-4000-8000-000000000002', 'Idempotency bot fixture'),
  ('95000000-0000-4000-8000-000000000003', 'Idempotency other fixture');

INSERT INTO public.workspaces (id, name, workspace_type, created_by, timezone, reporting_currency)
VALUES
  ('96000000-0000-4000-8000-000000000001', 'Idempotency web workspace', 'personal',
   '95000000-0000-4000-8000-000000000001', 'Asia/Dhaka', 'BDT'),
  ('96000000-0000-4000-8000-000000000002', 'Idempotency bot workspace', 'personal',
   '95000000-0000-4000-8000-000000000002', 'Asia/Dhaka', 'BDT'),
  ('96000000-0000-4000-8000-000000000003', 'Idempotency other workspace', 'personal',
   '95000000-0000-4000-8000-000000000003', 'Asia/Dhaka', 'BDT');

INSERT INTO public.workspace_members (workspace_id, user_id, role, status, joined_at, created_by)
VALUES
  ('96000000-0000-4000-8000-000000000001', '95000000-0000-4000-8000-000000000001', 'owner', 'active', now(), '95000000-0000-4000-8000-000000000001'),
  ('96000000-0000-4000-8000-000000000002', '95000000-0000-4000-8000-000000000002', 'owner', 'active', now(), '95000000-0000-4000-8000-000000000002'),
  ('96000000-0000-4000-8000-000000000003', '95000000-0000-4000-8000-000000000003', 'owner', 'active', now(), '95000000-0000-4000-8000-000000000003');

INSERT INTO public.user_settings (user_id, preferred_currency, timezone)
VALUES
  ('95000000-0000-4000-8000-000000000001', 'BDT', 'Asia/Dhaka'),
  ('95000000-0000-4000-8000-000000000002', 'BDT', 'Asia/Dhaka'),
  ('95000000-0000-4000-8000-000000000003', 'BDT', 'Asia/Dhaka');

INSERT INTO public.financial_accounts (
  id, workspace_id, name, account_type, account_class, currency_code, opening_at
)
VALUES
  ('97000000-0000-4000-8000-000000000001', '96000000-0000-4000-8000-000000000001',
   'Web cash', 'cash', 'asset', 'BDT', now() - interval '10 days'),
  ('97000000-0000-4000-8000-000000000002', '96000000-0000-4000-8000-000000000001',
   'Web bank', 'bank', 'asset', 'BDT', now() - interval '10 days'),
  ('97000000-0000-4000-8000-000000000003', '96000000-0000-4000-8000-000000000002',
   'Bot cash', 'cash', 'asset', 'BDT', now() - interval '10 days'),
  ('97000000-0000-4000-8000-000000000004', '96000000-0000-4000-8000-000000000003',
   'Other cash', 'cash', 'asset', 'BDT', now() - interval '10 days');

INSERT INTO public.categories (id, workspace_id, name, category_type, is_system)
VALUES
  ('98000000-0000-4000-8000-000000000001', '96000000-0000-4000-8000-000000000001', 'Test income', 'income', false),
  ('98000000-0000-4000-8000-000000000002', '96000000-0000-4000-8000-000000000001', 'Test expense', 'expense', false),
  ('98000000-0000-4000-8000-000000000003', '96000000-0000-4000-8000-000000000001', 'Other expense', 'expense', false),
  ('98000000-0000-4000-8000-000000000004', '96000000-0000-4000-8000-000000000002', 'Test expense', 'expense', false);

INSERT INTO public.telegram_accounts (user_id, telegram_user_id, status)
VALUES
  ('95000000-0000-4000-8000-000000000002', 9500000002, 'active'),
  ('95000000-0000-4000-8000-000000000003', 9500000003, 'active');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '95000000-0000-4000-8000-000000000001', true);

DO $$
DECLARE
  v_workspace uuid := '96000000-0000-4000-8000-000000000001';
  v_cash uuid := '97000000-0000-4000-8000-000000000001';
  v_bank uuid := '97000000-0000-4000-8000-000000000002';
  v_income_category uuid := '98000000-0000-4000-8000-000000000001';
  v_expense_category uuid := '98000000-0000-4000-8000-000000000002';
  v_other_category uuid := '98000000-0000-4000-8000-000000000003';
  v_date timestamptz := now() - interval '1 hour';
  v_tx uuid;
  v_retry uuid;
  v_transfer uuid;
  v_reversed uuid;
  v_original uuid;
  v_correction jsonb;
  v_account uuid;
  v_rejected boolean;
  v_splits jsonb;
  v_other_original uuid;
BEGIN
  v_account := public.create_financial_account(
    v_workspace, 'Idempotency account', 'savings', 'asset', 'BDT', 5000,
    'fixture', 'idem-account-0001'
  );
  IF public.create_financial_account(
      v_workspace, 'Idempotency account', 'savings', 'asset', 'BDT', 5000,
      'fixture', 'idem-account-0001'
    ) <> v_account
     OR (SELECT count(*) FROM public.financial_accounts
         WHERE workspace_id = v_workspace AND name = 'Idempotency account') <> 1 THEN
    RAISE EXCEPTION 'Identical account-creation retry did not return the original account';
  END IF;
  v_rejected := false;
  BEGIN
    PERFORM public.create_financial_account(
      v_workspace, 'Idempotency account', 'savings', 'asset', 'BDT', 5001,
      'fixture', 'idem-account-0001'
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Account creation accepted a changed request with the same key';
  END IF;

  v_splits := jsonb_build_array(jsonb_build_object(
    'category_id', v_expense_category, 'amount_minor', 2000,
    'description', 'Lunch', 'split_order', 1
  ));
  v_tx := public.post_income_expense(
    v_workspace, v_cash, 'expense', 2000, 'BDT', v_date,
    'Lunch', NULL, 'idem-income-0001', v_splits, NULL
  );
  v_retry := public.post_income_expense(
    v_workspace, v_cash, 'expense', 2000, 'BDT', v_date,
    'Lunch', NULL, 'idem-income-0001', v_splits, NULL
  );
  IF v_retry <> v_tx OR (SELECT count(*) FROM public.transactions
      WHERE workspace_id = v_workspace AND source = 'web' AND idempotency_key = 'idem-income-0001') <> 1 THEN
    RAISE EXCEPTION 'Identical income/expense retry did not return the original transaction';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.post_income_expense(
      v_workspace, v_cash, 'expense', 2500, 'BDT', v_date,
      'Lunch', NULL, 'idem-income-0001',
      jsonb_build_array(jsonb_build_object(
        'category_id', v_expense_category, 'amount_minor', 2500,
        'description', 'Lunch', 'split_order', 1
      )), NULL
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Income/expense replay accepted a changed amount';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.post_income_expense(
      v_workspace, v_cash, 'expense', 2000, 'BDT', v_date + interval '1 day',
      'Lunch', NULL, 'idem-income-0001', v_splits, NULL
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Income/expense replay accepted a changed date';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.post_income_expense(
      v_workspace, v_cash, 'expense', 2000, 'BDT', v_date,
      'Lunch', NULL, 'idem-income-0001',
      jsonb_build_array(jsonb_build_object(
        'category_id', v_other_category, 'amount_minor', 2000,
        'description', 'Lunch', 'split_order', 1
      )), NULL
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Income/expense replay accepted a changed category';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.post_income_expense(
      v_workspace, v_bank, 'expense', 2000, 'BDT', v_date,
      'Lunch', NULL, 'idem-income-0001', v_splits, NULL
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Income/expense replay accepted a changed account';
  END IF;

  v_transfer := public.post_transfer(
    v_workspace, v_cash, v_bank, 700, v_date, 'Move funds', 'idem-transfer-0001'
  );
  IF public.post_transfer(
      v_workspace, v_cash, v_bank, 700, v_date, 'Move funds', 'idem-transfer-0001'
    ) <> v_transfer
     OR (SELECT count(*) FROM public.transactions
         WHERE workspace_id = v_workspace AND idempotency_key = 'idem-transfer-0001') <> 1 THEN
    RAISE EXCEPTION 'Identical transfer retry did not return the original transaction';
  END IF;
  v_rejected := false;
  BEGIN
    PERFORM public.post_transfer(
      v_workspace, v_cash, v_bank, 701, v_date, 'Move funds', 'idem-transfer-0001'
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Transfer replay accepted a changed amount';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.post_transfer(
      v_workspace, v_cash, v_bank, 700, v_date + interval '1 day',
      'Move funds', 'idem-transfer-0001'
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Transfer replay accepted a changed date';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.post_transfer(
      v_workspace, v_bank, v_cash, 700, v_date, 'Move funds', 'idem-transfer-0001'
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Transfer replay accepted changed source and destination accounts';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.post_transfer(
      v_workspace, v_bank, v_cash, 700, v_date, 'Move funds', 'idem-income-0001'
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'A transaction key was reused for a different operation';
  END IF;

  v_original := public.post_income_expense(
    v_workspace, v_cash, 'income', 3000, 'BDT', v_date,
    'Original income', NULL, 'idem-reverse-source', jsonb_build_array(jsonb_build_object(
      'category_id', v_income_category, 'amount_minor', 3000,
      'description', 'Original income', 'split_order', 1
    )), NULL
  );
  v_reversed := public.reverse_transaction(v_workspace, v_original, 'Duplicate correction', 'idem-reverse-0001');
  IF public.reverse_transaction(v_workspace, v_original, 'Duplicate correction', 'idem-reverse-0001') <> v_reversed
     OR (SELECT count(*) FROM public.transactions
         WHERE workspace_id = v_workspace AND idempotency_key = 'idem-reverse-0001') <> 1 THEN
    RAISE EXCEPTION 'Identical reversal retry did not return the original reversal';
  END IF;
  v_rejected := false;
  BEGIN
    PERFORM public.reverse_transaction(v_workspace, v_original, 'Different reason', 'idem-reverse-0001');
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Reversal replay accepted a changed reason';
  END IF;
  v_rejected := false;
  BEGIN
    PERFORM public.reverse_transaction(v_workspace, v_tx, 'Duplicate correction', 'idem-reverse-0001');
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Reversal replay accepted a different original transaction';
  END IF;

  v_original := public.post_income_expense(
    v_workspace, v_cash, 'income', 4500, 'BDT', v_date,
    'Correct me', NULL, 'idem-correction-source', jsonb_build_array(jsonb_build_object(
      'category_id', v_income_category, 'amount_minor', 4500,
      'description', 'Correct me', 'split_order', 1
    )), NULL
  );
  v_splits := jsonb_build_array(jsonb_build_object(
    'category_id', v_expense_category, 'amount_minor', 1500,
    'description', 'Corrected expense', 'split_order', 1
  ));
  v_correction := public.correct_income_expense(
    v_workspace, v_original, v_bank, 'expense', 1500, 'BDT',
    v_date + interval '1 minute', 'Corrected expense', 'idem-correction-0001', v_splits
  );
  IF v_correction->>'duplicate' <> 'false' THEN
    RAISE EXCEPTION 'First correction did not report a new operation';
  END IF;
  v_retry := (public.correct_income_expense(
    v_workspace, v_original, v_bank, 'expense', 1500, 'BDT',
    v_date + interval '1 minute', 'Corrected expense', 'idem-correction-0001', v_splits
  )->>'transaction_id')::uuid;
  IF v_retry IS DISTINCT FROM (v_correction->>'transaction_id')::uuid
     OR (public.correct_income_expense(
       v_workspace, v_original, v_bank, 'expense', 1500, 'BDT',
       v_date + interval '1 minute', 'Corrected expense', 'idem-correction-0001', v_splits
     )->>'duplicate') <> 'true' THEN
    RAISE EXCEPTION 'Identical correction retry did not return the original result';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.correct_income_expense(
      v_workspace, v_original, v_bank, 'expense', 1600, 'BDT',
      v_date + interval '1 minute', 'Corrected expense', 'idem-correction-0001',
      jsonb_build_array(jsonb_build_object(
        'category_id', v_expense_category, 'amount_minor', 1600,
        'description', 'Corrected expense', 'split_order', 1
      ))
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Correction replay accepted a changed amount';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.correct_income_expense(
      v_workspace, v_original, v_bank, 'expense', 1500, 'BDT',
      v_date + interval '2 minutes', 'Corrected expense', 'idem-correction-0001', v_splits
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Correction replay accepted a changed date';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.correct_income_expense(
      v_workspace, v_original, v_cash, 'expense', 1500, 'BDT',
      v_date + interval '1 minute', 'Corrected expense', 'idem-correction-0001', v_splits
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Correction replay accepted a changed account';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.correct_income_expense(
      v_workspace, v_original, v_bank, 'expense', 1500, 'BDT',
      v_date + interval '1 minute', 'Altered description', 'idem-correction-0001', v_splits
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Correction replay accepted a changed description';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.correct_income_expense(
      v_workspace, v_original, v_bank, 'expense', 1500, 'BDT',
      v_date + interval '1 minute', 'Corrected expense', 'idem-correction-0001',
      jsonb_build_array(jsonb_build_object(
        'category_id', v_other_category, 'amount_minor', 1500,
        'description', 'Corrected expense', 'split_order', 1
      ))
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Correction replay accepted changed split details';
  END IF;

  v_other_original := public.post_income_expense(
    v_workspace, v_cash, 'income', 1000, 'BDT', v_date,
    'Different original', NULL, 'idem-correction-other-source',
    jsonb_build_array(jsonb_build_object(
      'category_id', v_income_category, 'amount_minor', 1000,
      'description', 'Different original', 'split_order', 1
    )), NULL
  );
  v_rejected := false;
  BEGIN
    PERFORM public.correct_income_expense(
      v_workspace, v_other_original, v_bank, 'expense', 1500, 'BDT',
      v_date + interval '1 minute', 'Corrected expense', 'idem-correction-0001', v_splits
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Correction replay accepted a different original transaction';
  END IF;

  IF (SELECT count(*) FROM public.transactions
      WHERE workspace_id = v_workspace
        AND idempotency_key IN ('edit:idem-correction-0001:replacement',
                                'edit:idem-correction-0001:reversal')) <> 2 THEN
    RAISE EXCEPTION 'Rejected correction replays changed the original ledger effects';
  END IF;
END;
$$;

SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
RESET ROLE;
SET LOCAL ROLE service_role;

DO $$
DECLARE
  v_telegram_user_id bigint := 9500000002;
  v_workspace uuid := '96000000-0000-4000-8000-000000000002';
  v_today date := timezone('Asia/Dhaka', now())::date;
  v_opened date := timezone('Asia/Dhaka', now())::date - 1;
  v_transaction_result jsonb;
  v_transaction_duplicate jsonb;
  v_debt uuid;
  v_other_debt uuid;
  v_result jsonb;
  v_duplicate jsonb;
  v_rejected boolean;
  v_key uuid := 'a2000000-0000-4000-8000-000000000001';
  v_create_key uuid := 'a2000000-0000-4000-8000-000000000002';
BEGIN
  v_transaction_result := public.bot_post_income_expense(
    v_telegram_user_id, 'expense', 20, 'Test expense',
    'Bot idempotent expense', v_today - 1, 'idem-bot-transaction-0001'
  );
  IF v_transaction_result->>'duplicate' <> 'false' THEN
    RAISE EXCEPTION 'First bot transaction was not recorded';
  END IF;
  v_transaction_duplicate := public.bot_post_income_expense(
    v_telegram_user_id, 'expense', 20, 'Test expense',
    'Bot idempotent expense', v_today - 1, 'idem-bot-transaction-0001'
  );
  IF v_transaction_duplicate->>'duplicate' <> 'true'
     OR (v_transaction_duplicate->>'transaction_id')::uuid
        IS DISTINCT FROM (v_transaction_result->>'transaction_id')::uuid THEN
    RAISE EXCEPTION 'Identical bot transaction retry did not return the original transaction';
  END IF;
  v_rejected := false;
  BEGIN
    PERFORM public.bot_post_income_expense(
      v_telegram_user_id, 'expense', 21, 'Test expense',
      'Bot idempotent expense', v_today - 1, 'idem-bot-transaction-0001'
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Bot transaction replay accepted a changed amount';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.bot_post_income_expense(
      v_telegram_user_id, 'expense', 20, 'Test expense',
      'Bot idempotent expense', v_today - 2, 'idem-bot-transaction-0001'
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Bot transaction replay accepted a changed date';
  END IF;

  v_result := public.bot_create_debt_credit(
    v_telegram_user_id, 'debt', 'Mina', 1000, 'Borrowed for repairs',
    v_opened, NULL, v_create_key
  );
  v_debt := (v_result->>'id')::uuid;
  IF v_result->>'duplicate' <> 'false' THEN
    RAISE EXCEPTION 'First bot debt operation was not recorded';
  END IF;
  v_duplicate := public.bot_create_debt_credit(
    v_telegram_user_id, 'debt', 'Mina', 1000, 'Borrowed for repairs',
    v_opened, NULL, v_create_key
  );
  IF v_duplicate->>'duplicate' <> 'true'
     OR (v_duplicate->>'id')::uuid IS DISTINCT FROM v_debt THEN
    RAISE EXCEPTION 'Identical bot debt retry did not return the original debt';
  END IF;

  v_result := public.bot_create_debt_credit(
    v_telegram_user_id, 'debt', 'Other', 800, 'Second record',
    v_opened, NULL, 'a2000000-0000-4000-8000-000000000003'
  );
  v_other_debt := (v_result->>'id')::uuid;

  v_result := public.bot_settle_debt_credit(
    v_telegram_user_id, v_debt, 100, 25, 10, v_today, v_key
  );
  IF v_result->>'duplicate' <> 'false'
     OR (v_result->>'balance_minor')::bigint <> 90000 THEN
    RAISE EXCEPTION 'First bot settlement returned an incorrect result';
  END IF;
  v_duplicate := public.bot_settle_debt_credit(
    v_telegram_user_id, v_debt, 100, 25, 10, v_today, v_key
  );
  IF v_duplicate->>'duplicate' <> 'true'
     OR (v_duplicate->>'balance_minor')::bigint <> 90000
     OR v_duplicate->>'status' <> 'partially_settled' THEN
    RAISE EXCEPTION 'Identical bot settlement retry did not return its original result';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.bot_settle_debt_credit(
      v_telegram_user_id, v_debt, 101, 25, 10, v_today, v_key
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Bot settlement replay accepted a changed amount';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.bot_settle_debt_credit(
      v_telegram_user_id, v_debt, 100, 25, 10, v_today - 1, v_key
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Bot settlement replay accepted a changed date';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.bot_settle_debt_credit(
      v_telegram_user_id, v_other_debt, 100, 25, 10, v_today, v_key
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Bot settlement replay accepted a different obligation';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.bot_settle_debt_credit(
      v_telegram_user_id, v_debt, 1000, 0, 0, v_opened, v_create_key
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Bot debt-creation key was reused as a settlement';
  END IF;

  IF has_function_privilege(
       'authenticated',
       'public.bot_settle_debt_credit(bigint,uuid,numeric,numeric,numeric,date,uuid)',
       'EXECUTE'
     )
     OR NOT has_function_privilege(
       'service_role',
       'public.bot_settle_debt_credit(bigint,uuid,numeric,numeric,numeric,date,uuid)',
       'EXECUTE'
     ) THEN
    RAISE EXCEPTION 'Bot settlement authorization grants changed unexpectedly';
  END IF;
END;
$$;

RESET ROLE;
DO $$
BEGIN
  IF (SELECT count(*) FROM public.debt_credit_events
      WHERE workspace_id = '96000000-0000-4000-8000-000000000002'
        AND idempotency_key = 'a2000000-0000-4000-8000-000000000001') <> 1
     OR (SELECT outstanding_minor FROM public.debt_credit_records
         WHERE workspace_id = '96000000-0000-4000-8000-000000000002'
           AND person_name = 'Mina') <> 90000
     OR (SELECT count(*) FROM public.transactions
         WHERE workspace_id = '96000000-0000-4000-8000-000000000002'
           AND idempotency_key LIKE 'ob:a2000000-0000-4000-8000-000000000001:%') <> 3
     OR (SELECT count(*) FROM public.transactions
         WHERE workspace_id = '96000000-0000-4000-8000-000000000002'
           AND source = 'telegram'
           AND idempotency_key = 'idem-bot-transaction-0001') <> 1 THEN
    RAISE EXCEPTION 'Rejected bot settlement replays changed the original financial effects';
  END IF;
END;
$$;
UPDATE public.user_settings
SET preferred_currency = 'JPY'
WHERE user_id = '95000000-0000-4000-8000-000000000002';
SELECT set_config(
  'test.bot_debt_id',
  (SELECT id::text FROM public.debt_credit_records
   WHERE workspace_id = '96000000-0000-4000-8000-000000000002'
     AND person_name = 'Mina'),
  true
);
SET LOCAL ROLE service_role;
DO $$
DECLARE
  v_result jsonb;
BEGIN
  v_result := public.bot_settle_debt_credit(
    9500000002, current_setting('test.bot_debt_id')::uuid,
    100, 25, 10, timezone('Asia/Dhaka', now())::date,
    'a2000000-0000-4000-8000-000000000001'
  );
  IF v_result->>'duplicate' <> 'true'
     OR (v_result->>'balance_minor')::bigint <> 90000
     OR v_result->>'currency_code' <> 'BDT' THEN
    RAISE EXCEPTION 'Bot settlement retry changed when the preferred currency changed';
  END IF;
END;
$$;
RESET ROLE;
UPDATE public.user_settings
SET preferred_currency = 'BDT'
WHERE user_id = '95000000-0000-4000-8000-000000000002';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '95000000-0000-4000-8000-000000000002', true);

DO $$
DECLARE
  v_workspace uuid := '96000000-0000-4000-8000-000000000002';
  v_today date := timezone('Asia/Dhaka', now())::date;
  v_debt uuid;
  v_other_debt uuid;
  v_result jsonb;
  v_duplicate jsonb;
  v_rejected boolean;
  v_create_key uuid := 'a3000000-0000-4000-8000-000000000001';
  v_settle_key uuid := 'a3000000-0000-4000-8000-000000000002';
BEGIN
  v_result := public.web_create_debt_credit(
    v_workspace, 'credit', 'Rafi', 500, 'Lent for books',
    v_today - 1, NULL, v_create_key
  );
  v_debt := (v_result->>'id')::uuid;
  v_duplicate := public.web_create_debt_credit(
    v_workspace, 'credit', 'Rafi', 500, 'Lent for books',
    v_today - 1, NULL, v_create_key
  );
  IF v_duplicate->>'duplicate' <> 'true'
     OR (v_duplicate->>'id')::uuid IS DISTINCT FROM v_debt THEN
    RAISE EXCEPTION 'Identical web debt creation retry did not return the original record';
  END IF;
  PERFORM public.web_edit_debt_credit(
    v_workspace, v_debt, 'Rafi updated', 'Edited after creation', v_today + 1
  );
  v_duplicate := public.web_create_debt_credit(
    v_workspace, 'credit', 'Rafi', 500, 'Lent for books',
    v_today - 1, NULL, v_create_key
  );
  IF v_duplicate->>'duplicate' <> 'true'
     OR v_duplicate->>'person_name' <> 'Rafi' THEN
    RAISE EXCEPTION 'Debt creation retry did not use the immutable original request snapshot';
  END IF;
  v_rejected := false;
  BEGIN
    PERFORM public.web_create_debt_credit(
      v_workspace, 'credit', 'Rafi updated', 500, 'Edited after creation',
      v_today - 1, v_today + 1, v_create_key
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Debt creation replay accepted details matching a subsequently edited record';
  END IF;

  v_result := public.web_create_debt_credit(
    v_workspace, 'debt', 'Second web record', 300, 'Separate obligation',
    v_today - 1, NULL, 'a3000000-0000-4000-8000-000000000003'
  );
  v_other_debt := (v_result->>'id')::uuid;

  v_result := public.web_settle_debt_credit(
    v_workspace, v_debt, 10, 1, 0, v_today, v_settle_key
  );
  IF v_result->>'duplicate' <> 'false'
     OR (v_result->>'balance_minor')::bigint <> 49000 THEN
    RAISE EXCEPTION 'First web settlement returned an incorrect result';
  END IF;
  v_duplicate := public.web_settle_debt_credit(
    v_workspace, v_debt, 10, 1, 0, v_today, v_settle_key
  );
  IF v_duplicate->>'duplicate' <> 'true'
     OR (v_duplicate->>'balance_minor')::bigint <> 49000 THEN
    RAISE EXCEPTION 'Identical web settlement retry did not return the original result';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.web_settle_debt_credit(
      v_workspace, v_debt, 11, 1, 0, v_today, v_settle_key
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Web settlement replay accepted a changed amount';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.web_settle_debt_credit(
      v_workspace, v_debt, 10, 1, 0, v_today - 1, v_settle_key
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Web settlement replay accepted a changed date';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.web_settle_debt_credit(
      v_workspace, v_other_debt, 10, 1, 0, v_today, v_settle_key
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Web settlement replay accepted a different obligation';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.web_settle_debt_credit(
      v_workspace, v_debt, 500, 0, 0, v_today - 1, v_create_key
    );
  EXCEPTION WHEN SQLSTATE '23505' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Web debt-creation key was reused as a settlement';
  END IF;

  IF (SELECT count(*) FROM public.debt_credit_events
      WHERE workspace_id = v_workspace AND idempotency_key = v_settle_key) <> 1
     OR (SELECT outstanding_minor FROM public.debt_credit_records WHERE id = v_debt) <> 49000 THEN
    RAISE EXCEPTION 'Rejected web settlement replays changed the original event or balance';
  END IF;
END;
$$;

RESET ROLE;
DO $$
BEGIN
  IF (SELECT count(*) FROM public.transactions
      WHERE workspace_id = '96000000-0000-4000-8000-000000000002'
        AND idempotency_key LIKE 'web-ob:a3000000-0000-4000-8000-000000000002:%') <> 2 THEN
    RAISE EXCEPTION 'Web settlement retries created duplicate ledger transactions';
  END IF;
END;
$$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '95000000-0000-4000-8000-000000000003', true);

DO $$
DECLARE
  v_rejected boolean := false;
BEGIN
  BEGIN
    PERFORM public.post_income_expense(
      '96000000-0000-4000-8000-000000000001',
      '97000000-0000-4000-8000-000000000001',
      'expense', 100, 'BDT', now(), 'Unauthorized', NULL,
      'idem-unauthorized-0001', '[]'::jsonb, NULL
    );
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Unauthorized workspace transaction write was accepted';
  END IF;

  v_rejected := false;
  BEGIN
    PERFORM public.web_settle_debt_credit(
      '96000000-0000-4000-8000-000000000002',
      (SELECT id FROM public.debt_credit_records
       WHERE workspace_id = '96000000-0000-4000-8000-000000000002'
         AND person_name = 'Rafi'),
      1, 0, 0, timezone('Asia/Dhaka', now())::date,
      'a4000000-0000-4000-8000-000000000001'
    );
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Unauthorized cross-workspace settlement was accepted';
  END IF;
END;
$$;

RESET ROLE;
SET LOCAL ROLE service_role;
DO $$
DECLARE
  v_rejected boolean := false;
BEGIN
  BEGIN
    PERFORM public.bot_settle_debt_credit(
      9500000003,
      'a5000000-0000-4000-8000-000000000001',
      1, 0, 0, timezone('Asia/Dhaka', now())::date,
      'a4000000-0000-4000-8000-000000000002'
    );
  EXCEPTION WHEN SQLSTATE '42501' THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Telegram identity from another workspace settled a debt';
  END IF;
END;
$$;

RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
