BEGIN;

DO $$
DECLARE
  v_workspace uuid := gen_random_uuid();
  v_other_workspace uuid := gen_random_uuid();
  v_cash uuid := gen_random_uuid();
  v_bank uuid := gen_random_uuid();
  v_card uuid := gen_random_uuid();
  v_future_account uuid := gen_random_uuid();
  v_usd uuid := gen_random_uuid();
  v_income_category uuid := gen_random_uuid();
  v_expense_category uuid := gen_random_uuid();
  v_income_tx uuid := gen_random_uuid();
  v_expense_tx uuid := gen_random_uuid();
  v_transfer_tx uuid := gen_random_uuid();
  v_reversal_tx uuid := gen_random_uuid();
  v_card_expense_tx uuid := gen_random_uuid();
  v_card_payment_tx uuid := gen_random_uuid();
  v_invalid_split_tx uuid := gen_random_uuid();
  v_invalid_transfer_tx uuid := gen_random_uuid();
  v_before_opening_tx uuid := gen_random_uuid();
  v_income_entry uuid := gen_random_uuid();
  v_expense_entry uuid := gen_random_uuid();
  v_cash_balance numeric;
  v_card_balance numeric;
  v_income_total numeric;
  v_expense_total numeric;
  v_rows bigint;
BEGIN
  INSERT INTO public.workspaces (id, name, workspace_type)
  VALUES (v_workspace, 'Synthetic workspace', 'personal'),
         (v_other_workspace, 'Synthetic other workspace', 'shared');

  INSERT INTO public.categories (id, workspace_id, name, category_type)
  VALUES (v_income_category, v_workspace, 'Test income', 'income'),
         (v_expense_category, v_workspace, 'Test expense', 'expense');

  INSERT INTO public.financial_accounts
    (id, workspace_id, name, account_type, account_class, currency_code, opening_balance_minor)
  VALUES (v_cash, v_workspace, 'Test cash', 'cash', 'asset', 'BDT', 10000),
         (v_bank, v_workspace, 'Test bank', 'bank', 'asset', 'BDT', 0),
         (v_card, v_workspace, 'Test card', 'credit_card', 'liability', 'BDT', -3000),
         (v_usd, v_other_workspace, 'Other workspace USD', 'bank', 'asset', 'USD', 0);
  INSERT INTO public.financial_accounts
    (id, workspace_id, name, account_type, account_class, currency_code, opening_at)
  VALUES (v_future_account, v_workspace, 'Future opening test', 'cash', 'asset', 'BDT', now() + interval '1 day');

  INSERT INTO public.transactions
    (id, workspace_id, transaction_type, amount_minor, currency_code, idempotency_key, source)
  VALUES (v_income_tx, v_workspace, 'income', 2500, 'BDT', 'test-income-1', 'web'),
         (v_expense_tx, v_workspace, 'expense', 500, 'BDT', 'test-expense-1', 'web');
  INSERT INTO public.transaction_splits
    (transaction_id, workspace_id, category_id, amount_minor)
  VALUES (v_income_tx, v_workspace, v_income_category, 2500),
         (v_expense_tx, v_workspace, v_expense_category, 500);
  INSERT INTO public.account_entries
    (id, workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
  VALUES (gen_random_uuid(), v_workspace, v_cash, v_income_tx, 'income', 2500, 'BDT'),
         (v_expense_entry, v_workspace, v_cash, v_expense_tx, 'expense', -500, 'BDT');

  INSERT INTO public.transactions
    (id, workspace_id, transaction_type, amount_minor, currency_code, idempotency_key, source)
  VALUES (v_transfer_tx, v_workspace, 'transfer', 2000, 'BDT', 'test-transfer-1', 'web');
  INSERT INTO public.account_entries
    (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
  VALUES (v_workspace, v_cash, v_transfer_tx, 'transfer', -2000, 'BDT'),
         (v_workspace, v_bank, v_transfer_tx, 'transfer', 2000, 'BDT');

  INSERT INTO public.transactions
    (id, workspace_id, transaction_type, amount_minor, currency_code, idempotency_key, source)
  VALUES (v_card_expense_tx, v_workspace, 'expense', 1200, 'BDT', 'test-card-expense-1', 'web');
  INSERT INTO public.transaction_splits
    (transaction_id, workspace_id, category_id, amount_minor)
  VALUES (v_card_expense_tx, v_workspace, v_expense_category, 1200);
  INSERT INTO public.account_entries
    (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
  VALUES (v_workspace, v_card, v_card_expense_tx, 'expense', -1200, 'BDT');

  INSERT INTO public.transactions
    (id, workspace_id, transaction_type, amount_minor, currency_code, idempotency_key, source)
  VALUES (v_card_payment_tx, v_workspace, 'transfer', 800, 'BDT', 'test-card-payment-1', 'web');
  INSERT INTO public.account_entries
    (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
  VALUES (v_workspace, v_cash, v_card_payment_tx, 'transfer', -800, 'BDT'),
         (v_workspace, v_card, v_card_payment_tx, 'transfer', 800, 'BDT');

  INSERT INTO public.transactions
    (id, workspace_id, transaction_type, amount_minor, currency_code, idempotency_key,
     source, reversed_transaction_id, reversal_reason)
  VALUES (v_reversal_tx, v_workspace, 'expense', 500, 'BDT', 'test-reversal-1', 'web',
          v_expense_tx, 'Synthetic test correction');
  INSERT INTO public.transaction_splits
    (transaction_id, workspace_id, category_id, amount_minor)
  VALUES (v_reversal_tx, v_workspace, v_expense_category, 500);
  INSERT INTO public.account_entries
    (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code, reversal_of_entry_id)
  VALUES (v_workspace, v_cash, v_reversal_tx, 'reversal', 500, 'BDT', v_expense_entry);

  SET CONSTRAINTS ALL IMMEDIATE;

  IF (SELECT status FROM public.transactions WHERE id = v_expense_tx) <> 'reversed' THEN
    RAISE EXCEPTION 'Original transaction was not marked reversed';
  END IF;

  SELECT opening_balance_minor + coalesce(sum(e.amount_minor), 0)
    INTO v_cash_balance
  FROM public.financial_accounts AS a
  LEFT JOIN public.account_entries AS e ON e.account_id = a.id
  WHERE a.id = v_cash
  GROUP BY a.opening_balance_minor;
  IF v_cash_balance <> 9700 THEN
    RAISE EXCEPTION 'Cash balance mismatch: expected 9700, got %', v_cash_balance;
  END IF;

  SELECT opening_balance_minor + coalesce(sum(e.amount_minor), 0)
    INTO v_card_balance
  FROM public.financial_accounts AS a
  LEFT JOIN public.account_entries AS e ON e.account_id = a.id
  WHERE a.id = v_card
  GROUP BY a.opening_balance_minor;
  IF v_card_balance <> -3400 THEN
    RAISE EXCEPTION 'Liability balance mismatch: expected -3400, got %', v_card_balance;
  END IF;

  SELECT coalesce(sum(CASE WHEN t.reversed_transaction_id IS NULL THEN s.amount_minor ELSE -s.amount_minor END), 0)
    INTO v_income_total
  FROM public.transactions AS t
  JOIN public.transaction_splits AS s ON s.transaction_id = t.id AND s.workspace_id = t.workspace_id
  WHERE t.workspace_id = v_workspace
    AND t.transaction_type = 'income'
    AND t.status IN ('posted', 'reversed');
  IF v_income_total <> 2500 THEN
    RAISE EXCEPTION 'Income report mismatch: expected 2500, got %', v_income_total;
  END IF;

  SELECT coalesce(sum(CASE WHEN t.reversed_transaction_id IS NULL THEN s.amount_minor ELSE -s.amount_minor END), 0)
    INTO v_expense_total
  FROM public.transactions AS t
  JOIN public.transaction_splits AS s ON s.transaction_id = t.id AND s.workspace_id = t.workspace_id
  WHERE t.workspace_id = v_workspace
    AND t.transaction_type = 'expense'
    AND t.status IN ('posted', 'reversed');
  IF v_expense_total <> 1200 THEN
    RAISE EXCEPTION 'Expense report mismatch after reversal: expected 1200, got %', v_expense_total;
  END IF;

  SELECT count(*) INTO v_rows
  FROM public.account_entries
  WHERE transaction_id = v_transfer_tx;
  IF v_rows <> 2 OR (SELECT sum(amount_minor) FROM public.account_entries WHERE transaction_id = v_transfer_tx) <> 0 THEN
    RAISE EXCEPTION 'Same-currency transfer entries do not balance';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'transactions'
      AND column_name = 'amount_minor' AND data_type = 'bigint'
  ) OR NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'account_entries'
      AND column_name = 'amount_minor' AND data_type = 'bigint'
  ) THEN
    RAISE EXCEPTION 'Monetary columns must be BIGINT';
  END IF;

  IF has_table_privilege('anon', 'public.transactions', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'public.transactions', 'SELECT')
     OR has_table_privilege('authenticated', 'public.transactions', 'INSERT')
     OR has_table_privilege('authenticated', 'public.account_entries', 'INSERT')
     OR has_table_privilege('authenticated', 'public.account_entries', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.account_entries', 'DELETE')
    OR has_function_privilege('anon', 'public.bot_post_income_expense(bigint,text,numeric,text,text,date,text)', 'EXECUTE')
    OR has_function_privilege('authenticated', 'public.bot_post_income_expense(bigint,text,numeric,text,text,date,text)', 'EXECUTE')
    OR NOT has_function_privilege('service_role', 'public.bot_post_income_expense(bigint,text,numeric,text,text,date,text)', 'EXECUTE')
    OR has_function_privilege('anon', 'public.bot_get_transaction_categories(bigint,text)', 'EXECUTE')
    OR has_function_privilege('authenticated', 'public.bot_get_transaction_categories(bigint,text)', 'EXECUTE')
    OR NOT has_function_privilege('service_role', 'public.bot_get_transaction_categories(bigint,text)', 'EXECUTE')
    OR has_function_privilege('anon', 'public.bot_list_debt_credit_history(bigint,text)', 'EXECUTE')
    OR has_function_privilege('authenticated', 'public.bot_list_debt_credit_history(bigint,text)', 'EXECUTE')
    OR NOT has_function_privilege('service_role', 'public.bot_list_debt_credit_history(bigint,text)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.bot_get_financial_summary(bigint,text)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.consume_bot_request_nonce(uuid,timestamptz)', 'EXECUTE') THEN
    RAISE EXCEPTION 'Unexpected anonymous, authenticated read, or direct ledger privileges';
  END IF;

  IF has_function_privilege('anon', 'public.ensure_authenticated_profile()', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.ensure_authenticated_profile()', 'EXECUTE') THEN
    RAISE EXCEPTION 'Verified profile initialization must only be executable by authenticated users';
  END IF;

  SELECT count(*) INTO v_rows
  FROM pg_class AS c
  JOIN pg_namespace AS n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relname IN (
      'profiles', 'user_settings', 'workspaces', 'workspace_members', 'user_roles',
      'telegram_accounts', 'categories', 'notifications', 'activity_logs', 'admin_logs',
      'financial_accounts', 'payment_methods', 'transactions', 'transaction_splits',
      'debt_credit_records', 'debt_credit_events',
      'account_entries', 'bot_updates', 'bot_events', 'bot_request_nonces'
    )
    AND c.relrowsecurity;
  IF v_rows <> 20 THEN
    RAISE EXCEPTION 'Expected RLS on 20 user/platform tables; found %', v_rows;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'transactions'
      AND policyname = 'transactions_select_members'
  ) OR EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename IN (
        'profiles', 'user_settings', 'workspaces', 'workspace_members', 'user_roles',
        'telegram_accounts', 'categories', 'notifications', 'activity_logs', 'admin_logs',
        'financial_accounts', 'payment_methods', 'transactions', 'transaction_splits',
        'debt_credit_records', 'debt_credit_events',
        'account_entries', 'bot_updates', 'bot_events', 'bot_request_nonces'
      )
      AND ('anon'::name = ANY (roles) OR qual = 'true' OR with_check = 'true')
  ) THEN
    RAISE EXCEPTION 'Missing workspace-scoped reads or an unsafe permissive policy exists';
  END IF;

  BEGIN
    INSERT INTO public.transactions
      (workspace_id, transaction_type, amount_minor, currency_code, idempotency_key, source)
    VALUES (v_workspace, 'gift', 1, 'BDT', 'invalid-type', 'web');
    RAISE EXCEPTION 'Invalid transaction type was accepted' USING ERRCODE = 'P0002';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.transactions
      (workspace_id, transaction_type, amount_minor, currency_code, idempotency_key, source)
    VALUES (v_workspace, 'income', 9000000000000001, 'BDT', 'over-limit', 'web');
    RAISE EXCEPTION 'Amount above the documented limit was accepted' USING ERRCODE = 'P0002';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.bot_updates (telegram_update_id, update_type)
    VALUES (900001, 'message'), (900001, 'message');
    RAISE EXCEPTION 'Duplicate Telegram update ID was accepted' USING ERRCODE = 'P0002';
  EXCEPTION WHEN unique_violation THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.transactions
      (id, workspace_id, transaction_type, amount_minor, currency_code, idempotency_key, source)
    VALUES (v_invalid_split_tx, v_workspace, 'income', 100, 'BDT', 'invalid-split', 'web');
    INSERT INTO public.transaction_splits (transaction_id, workspace_id, category_id, amount_minor)
    VALUES (v_invalid_split_tx, v_workspace, v_income_category, 99);
    INSERT INTO public.account_entries
      (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
    VALUES (v_workspace, v_cash, v_invalid_split_tx, 'income', 100, 'BDT');
    SET CONSTRAINTS transactions_integrity_after_change,
                    transaction_splits_integrity_after_change,
                    account_entries_integrity_after_change IMMEDIATE;
    RAISE EXCEPTION 'Mismatched split total was accepted' USING ERRCODE = 'P0002';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    NULL;
  END;

  BEGIN
    SET CONSTRAINTS transactions_integrity_after_change,
                    account_entries_integrity_after_change DEFERRED;
    INSERT INTO public.transactions
      (id, workspace_id, transaction_type, amount_minor, currency_code, idempotency_key, source,
       transaction_date)
    VALUES (v_before_opening_tx, v_workspace, 'income', 1, 'BDT', 'before-opening', 'web', now());
    INSERT INTO public.account_entries
      (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
    VALUES (v_workspace, v_future_account, v_before_opening_tx, 'income', 1, 'BDT');
    SET CONSTRAINTS transactions_integrity_after_change,
                    account_entries_integrity_after_change IMMEDIATE;
    RAISE EXCEPTION 'Transaction before account opening was accepted' USING ERRCODE = 'P0002';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    NULL;
  END;

  BEGIN
    SET CONSTRAINTS transactions_integrity_after_change,
                    transaction_splits_integrity_after_change,
                    account_entries_integrity_after_change DEFERRED;
    INSERT INTO public.transactions
      (id, workspace_id, transaction_type, amount_minor, currency_code, idempotency_key, source)
    VALUES (v_invalid_transfer_tx, v_workspace, 'transfer', 100, 'BDT', 'invalid-transfer', 'web');
    INSERT INTO public.account_entries
      (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
    VALUES (v_workspace, v_cash, v_invalid_transfer_tx, 'transfer', -100, 'BDT');
    SET CONSTRAINTS transactions_integrity_after_change,
                    account_entries_integrity_after_change IMMEDIATE;
    RAISE EXCEPTION 'Unbalanced transfer was accepted' USING ERRCODE = 'P0002';
  EXCEPTION WHEN SQLSTATE 'P0001' THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.transactions
      (workspace_id, transaction_type, amount_minor, currency_code, idempotency_key, source)
    VALUES (v_workspace, 'income', 1, 'BDT', 'test-income-1', 'web');
    RAISE EXCEPTION 'Duplicate idempotency key was accepted' USING ERRCODE = 'P0002';
  EXCEPTION WHEN unique_violation THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.account_entries
      (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
    VALUES (v_workspace, v_usd, v_transfer_tx, 'transfer', -2000, 'BDT');
    RAISE EXCEPTION 'Cross-workspace/account-currency ledger reference was accepted' USING ERRCODE = 'P0002';
  EXCEPTION WHEN foreign_key_violation THEN
    NULL;
  END;
END;
$$;

ROLLBACK;
