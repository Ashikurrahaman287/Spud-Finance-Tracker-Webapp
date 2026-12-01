CREATE OR REPLACE FUNCTION public.get_account_balance(p_account_id uuid)
RETURNS bigint
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, auth, public
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_balance bigint;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.financial_accounts a
    JOIN public.workspace_members wm ON wm.workspace_id = a.workspace_id
    WHERE a.id = p_account_id
      AND wm.user_id = v_user_id
      AND wm.status = 'active'
      AND wm.role IN ('owner', 'editor', 'viewer')
  ) THEN
    RAISE EXCEPTION 'Account not found or not authorized' USING ERRCODE = '42501';
  END IF;

  SELECT a.opening_balance_minor + coalesce(sum(e.amount_minor), 0)
  INTO v_balance
  FROM public.financial_accounts a
  LEFT JOIN public.account_entries e ON e.account_id = a.id
  WHERE a.id = p_account_id
  GROUP BY a.opening_balance_minor;

  RETURN v_balance;
END;
$$;

CREATE OR REPLACE FUNCTION public.reconcile_workspace(p_workspace_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, auth, public
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_missing_entries bigint;
  v_unbalanced_transfers bigint;
  v_currency_mismatches bigint;
  v_duplicate_entries bigint;
BEGIN
  IF v_user_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.workspace_members
    WHERE workspace_id = p_workspace_id AND user_id = v_user_id
      AND status = 'active' AND role IN ('owner', 'editor', 'viewer')
  ) THEN
    RAISE EXCEPTION 'Workspace not found or not authorized' USING ERRCODE = '42501';
  END IF;

  SELECT count(*) INTO v_missing_entries
  FROM public.transactions t
  WHERE t.workspace_id = p_workspace_id
    AND t.status = 'posted'
    AND NOT EXISTS (SELECT 1 FROM public.account_entries e WHERE e.transaction_id = t.id);

  SELECT count(*) INTO v_unbalanced_transfers
  FROM public.transactions t
  JOIN public.account_entries e ON e.transaction_id = t.id
  WHERE t.workspace_id = p_workspace_id AND t.transaction_type = 'transfer'
  GROUP BY t.id
  HAVING count(*) <> 2 OR sum(e.amount_minor) <> 0;

  SELECT count(*) INTO v_currency_mismatches
  FROM public.account_entries e
  JOIN public.financial_accounts a ON a.id = e.account_id
  WHERE e.workspace_id = p_workspace_id
    AND e.currency_code <> a.currency_code;

  SELECT count(*) INTO v_duplicate_entries
  FROM (
    SELECT transaction_id, account_id, count(*) n
    FROM public.account_entries
    WHERE workspace_id = p_workspace_id
    GROUP BY transaction_id, account_id
    HAVING count(*) > 1
  ) d;

  RETURN jsonb_build_object(
    'missing_entries', v_missing_entries,
    'unbalanced_transfers', coalesce(v_unbalanced_transfers, 0),
    'currency_mismatches', v_currency_mismatches,
    'duplicate_entries', v_duplicate_entries
  );
END;
$$;

REVOKE ALL ON FUNCTION public.get_account_balance(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.reconcile_workspace(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_account_balance(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.reconcile_workspace(uuid) TO authenticated;
