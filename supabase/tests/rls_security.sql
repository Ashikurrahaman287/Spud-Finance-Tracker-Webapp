BEGIN;

INSERT INTO auth.users (id, email, raw_user_meta_data)
VALUES
  ('00000000-0000-0000-0000-000000000001', 'rls-user-a@example.test', '{}'::jsonb),
  ('00000000-0000-0000-0000-000000000002', 'rls-user-b@example.test', '{}'::jsonb),
  ('00000000-0000-0000-0000-000000000003', 'rls-admin@example.test', '{}'::jsonb),
  ('00000000-0000-0000-0000-000000000004', 'rls-support@example.test', '{}'::jsonb);

INSERT INTO public.profiles (id, full_name)
VALUES
  ('00000000-0000-0000-0000-000000000001', 'RLS User A'),
  ('00000000-0000-0000-0000-000000000002', 'RLS User B'),
  ('00000000-0000-0000-0000-000000000003', 'RLS Admin'),
  ('00000000-0000-0000-0000-000000000004', 'RLS Support');

INSERT INTO public.workspaces (id, name, workspace_type, created_by)
VALUES
  ('10000000-0000-0000-0000-000000000001', 'User A private workspace', 'personal', '00000000-0000-0000-0000-000000000001'),
  ('10000000-0000-0000-0000-000000000002', 'User B private workspace', 'personal', '00000000-0000-0000-0000-000000000002');

INSERT INTO public.workspace_members (workspace_id, user_id, role, status, joined_at, created_by)
VALUES
  ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'owner', 'active', now(), '00000000-0000-0000-0000-000000000001'),
  ('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000002', 'owner', 'active', now(), '00000000-0000-0000-0000-000000000002');

INSERT INTO public.user_roles (user_id, role, granted_by, reason)
VALUES
  ('00000000-0000-0000-0000-000000000003', 'admin', '00000000-0000-0000-0000-000000000003', 'Synthetic RLS test role'),
  ('00000000-0000-0000-0000-000000000004', 'support', '00000000-0000-0000-0000-000000000003', 'Synthetic RLS test role');

INSERT INTO public.categories (id, workspace_id, name, category_type)
VALUES ('30000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'Test expense', 'expense');

INSERT INTO public.financial_accounts
  (id, workspace_id, name, account_type, account_class, currency_code)
VALUES
  ('40000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'A cash', 'cash', 'asset', 'BDT'),
  ('40000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', 'A bank', 'bank', 'asset', 'BDT'),
  ('40000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000002', 'B cash', 'cash', 'asset', 'BDT');

INSERT INTO public.transactions
  (id, workspace_id, created_by, transaction_type, amount_minor, currency_code, description, idempotency_key, source)
VALUES
  ('50000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'expense', 500, 'BDT', 'Synthetic expense', 'rls-test-a-expense', 'web');
INSERT INTO public.transaction_splits
  (transaction_id, workspace_id, category_id, amount_minor, split_order)
VALUES
  ('50000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000001', 500, 1);
INSERT INTO public.account_entries
  (workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code)
VALUES
  ('10000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000001', '50000000-0000-0000-0000-000000000001', 'expense', -500, 'BDT');
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', true);
DO $$
DECLARE
  v_count bigint;
  v_rows bigint;
  v_workspace uuid;
  v_transfer uuid;
  v_posted uuid;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.workspaces WHERE id = '10000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'User A cannot read own workspace';
  END IF;
  IF EXISTS (SELECT 1 FROM public.workspaces WHERE id = '10000000-0000-0000-0000-000000000002') THEN
    RAISE EXCEPTION 'User A can read User B workspace';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.financial_accounts WHERE id = '40000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'User A cannot read own financial account';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.transactions WHERE id = '50000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'User A cannot read own transaction';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.account_entries WHERE transaction_id = '50000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'User A cannot read own account entry';
  END IF;

  UPDATE public.profiles
  SET full_name = 'User A Updated', display_name = 'A Display'
  WHERE id = '00000000-0000-0000-0000-000000000001';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 1 THEN RAISE EXCEPTION 'User A cannot update allowed profile field'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = auth.uid() AND display_name = 'A Display'
  ) THEN
    RAISE EXCEPTION 'User A cannot read their updated display name';
  END IF;
  UPDATE public.profiles SET display_name = 'Unauthorized Display'
  WHERE id = '00000000-0000-0000-0000-000000000002';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'User A modified User B profile'; END IF;

  UPDATE public.financial_accounts SET name = 'A cash updated'
  WHERE id = '40000000-0000-0000-0000-000000000003';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'User A modified User B account'; END IF;

    IF NOT has_column_privilege('authenticated', 'public.profiles', 'display_name', 'UPDATE')
      OR has_column_privilege('authenticated', 'public.profiles', 'status', 'UPDATE')
     OR has_column_privilege('authenticated', 'public.profiles', 'status', 'INSERT')
     OR has_column_privilege('authenticated', 'public.categories', 'is_system', 'INSERT')
     OR has_column_privilege('authenticated', 'public.financial_accounts', 'is_active', 'INSERT')
     OR has_column_privilege('authenticated', 'public.financial_accounts', 'workspace_id', 'UPDATE') THEN
    RAISE EXCEPTION 'Authenticated role has a protected column privilege';
  END IF;

  IF has_table_privilege('authenticated', 'public.account_entries', 'INSERT')
     OR has_table_privilege('authenticated', 'public.account_entries', 'UPDATE')
     OR has_table_privilege('authenticated', 'public.account_entries', 'DELETE')
     OR has_table_privilege('authenticated', 'public.transactions', 'INSERT')
      OR has_table_privilege('authenticated', 'public.transactions', 'DELETE')
      OR has_table_privilege('authenticated', 'public.workspace_members', 'INSERT')
      OR has_table_privilege('authenticated', 'public.workspace_members', 'UPDATE')
      OR has_table_privilege('authenticated', 'public.user_roles', 'INSERT')
      OR has_table_privilege('authenticated', 'public.user_roles', 'UPDATE') THEN
    RAISE EXCEPTION 'Authenticated role has direct sensitive-table write privileges';
  END IF;

  BEGIN
    INSERT INTO public.workspace_members (workspace_id, user_id, role, status)
    VALUES ('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000001', 'owner', 'active');
    RAISE EXCEPTION 'User A directly joined an unrelated workspace';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    PERFORM public.set_workspace_member_role(
      '10000000-0000-0000-0000-000000000001',
      '00000000-0000-0000-0000-000000000001',
      'viewer'
    );
    RAISE EXCEPTION 'User A changed their own membership role';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    PERFORM public.invite_workspace_member(
      '10000000-0000-0000-0000-000000000001',
      '00000000-0000-0000-0000-000000000003',
      'owner'
    );
    RAISE EXCEPTION 'User A invited another member directly as owner';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;

  v_transfer := public.post_transfer(
    '10000000-0000-0000-0000-000000000001',
    '40000000-0000-0000-0000-000000000001',
    '40000000-0000-0000-0000-000000000002',
    1000, now(), 'Synthetic authorized transfer', 'rls-transfer-a'
  );
  SELECT count(*), coalesce(sum(amount_minor), 1)
    INTO v_count, v_rows
  FROM public.account_entries WHERE transaction_id = v_transfer;
  IF v_count <> 2 OR v_rows <> 0 THEN
    RAISE EXCEPTION 'Authorized transfer RPC did not create balanced ledger entries';
  END IF;

  v_posted := public.post_income_expense(
    '10000000-0000-0000-0000-000000000001',
    '40000000-0000-0000-0000-000000000001',
    'expense', 125, 'BDT', now(), 'Synthetic authorized expense', NULL,
    'rls-post-expense-a',
    '[{"category_id":"30000000-0000-0000-0000-000000000001","amount_minor":125,"description":"test","split_order":1}]'::jsonb,
    NULL
  );
  IF NOT EXISTS (SELECT 1 FROM public.transactions WHERE id = v_posted AND created_by = auth.uid()) THEN
    RAISE EXCEPTION 'Transaction RPC did not derive creator from auth.uid()';
  END IF;

  BEGIN
    PERFORM public.create_workspace('RLS RPC workspace', 'personal', 'UTC', 'BDT');
    RAISE EXCEPTION 'Workspace creation is unexpectedly executable';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', true);
DO $$
DECLARE
  v_rows bigint;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.workspaces WHERE id = '10000000-0000-0000-0000-000000000002') THEN
    RAISE EXCEPTION 'User B cannot read own workspace';
  END IF;
  IF EXISTS (SELECT 1 FROM public.workspaces WHERE id = '10000000-0000-0000-0000-000000000001')
     OR EXISTS (SELECT 1 FROM public.financial_accounts WHERE id = '40000000-0000-0000-0000-000000000001')
     OR EXISTS (SELECT 1 FROM public.transactions WHERE id = '50000000-0000-0000-0000-000000000001')
     OR EXISTS (SELECT 1 FROM public.account_entries WHERE transaction_id = '50000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'User B can read User A financial data';
  END IF;

  UPDATE public.financial_accounts SET name = 'Unauthorized change'
  WHERE id = '40000000-0000-0000-0000-000000000001';
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'User B modified User A account'; END IF;

  IF public.accept_workspace_invite('10000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'User B accepted an invitation they do not have';
  END IF;

  BEGIN
    INSERT INTO public.workspace_members (workspace_id, user_id, role, status)
    VALUES ('10000000-0000-0000-0000-000000000001', auth.uid(), 'owner', 'active');
    RAISE EXCEPTION 'User B directly added themselves to User A workspace';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    PERFORM public.post_transfer(
      '10000000-0000-0000-0000-000000000001',
      '40000000-0000-0000-0000-000000000001',
      '40000000-0000-0000-0000-000000000002',
      100, now(), 'Unauthorized transfer', 'rls-transfer-b'
    );
    RAISE EXCEPTION 'User B posted a transfer in User A workspace';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000003', true);
DO $$
DECLARE
  v_rows bigint;
BEGIN
  IF EXISTS (SELECT 1 FROM public.transactions WHERE workspace_id = '10000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'Admin role received routine access to private transactions';
  END IF;
  PERFORM public.record_admin_action('security.test', 'user', '00000000-0000-0000-0000-000000000002', 'Synthetic security test', '{}'::jsonb);
  SELECT count(*) INTO v_rows FROM public.admin_logs WHERE admin_user_id = auth.uid();
  IF v_rows <> 1 THEN RAISE EXCEPTION 'Admin cannot read their audited admin action'; END IF;
END;
$$;
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000004', true);
DO $$
DECLARE
  v_rows bigint;
BEGIN
  SELECT count(*) INTO v_rows FROM public.admin_logs;
  IF v_rows <> 0 THEN RAISE EXCEPTION 'Support role can read admin logs'; END IF;
  IF private.is_platform_admin() THEN RAISE EXCEPTION 'Support role was treated as platform admin'; END IF;
  IF EXISTS (SELECT 1 FROM public.transactions WHERE workspace_id = '10000000-0000-0000-0000-000000000001') THEN
    RAISE EXCEPTION 'Support role received routine financial access';
  END IF;
END;
$$;
RESET ROLE;

SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claim.sub', '', true);
DO $$
BEGIN
  BEGIN
    PERFORM count(*) FROM public.transactions;
    RAISE EXCEPTION 'Anonymous role read financial transactions';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM public.create_workspace('Anonymous workspace', 'personal', 'UTC', NULL);
    RAISE EXCEPTION 'Anonymous role created a workspace';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END;
$$;
RESET ROLE;

ROLLBACK;
