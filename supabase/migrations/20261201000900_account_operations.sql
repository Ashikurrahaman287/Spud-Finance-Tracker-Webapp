CREATE OR REPLACE FUNCTION public.create_financial_account(
  p_workspace_id uuid,
  p_name text,
  p_account_type text,
  p_account_class text,
  p_currency_code text,
  p_opening_balance_minor bigint,
  p_description text DEFAULT NULL,
  p_idempotency_key text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_account_id uuid;
BEGIN
  IF v_user_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.workspace_members
    WHERE workspace_id = p_workspace_id AND user_id = v_user_id
      AND status = 'active' AND role IN ('owner', 'editor')
  ) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 100
     OR p_account_type NOT IN ('cash','bank','mobile_wallet','savings','credit_card','liability','other_asset')
     OR p_account_class NOT IN ('asset','liability')
     OR p_currency_code IS NULL OR p_currency_code !~ '^[A-Z]{3}$'
     OR p_opening_balance_minor IS NULL OR abs(p_opening_balance_minor) > 9000000000000000
     OR (p_description IS NOT NULL AND length(p_description) > 500)
     OR (p_account_type IN ('credit_card','liability') AND p_account_class <> 'liability')
     OR (p_account_type NOT IN ('credit_card','liability') AND p_account_class <> 'asset') THEN
    RAISE EXCEPTION 'Invalid account values' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.financial_accounts
    WHERE workspace_id = p_workspace_id AND is_active
      AND lower(name) = lower(btrim(p_name))
  ) THEN
    RAISE EXCEPTION 'An active account with this name already exists' USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.financial_accounts (
    workspace_id, name, account_type, account_class, currency_code,
    opening_balance_minor, description
  ) VALUES (
    p_workspace_id, btrim(p_name), p_account_type, p_account_class,
    p_currency_code, p_opening_balance_minor, nullif(btrim(coalesce(p_description,'')), '')
  ) RETURNING id INTO v_account_id;

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, p_workspace_id, 'account.created', 'financial_account', v_account_id, 'web');
  RETURN v_account_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_financial_account_active(p_account_id uuid, p_is_active boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_workspace_id uuid;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='42501'; END IF;
  SELECT workspace_id INTO v_workspace_id FROM public.financial_accounts WHERE id=p_account_id;
  IF NOT FOUND OR NOT EXISTS (
    SELECT 1 FROM public.workspace_members
    WHERE workspace_id=v_workspace_id AND user_id=v_user_id
      AND status='active' AND role IN ('owner','editor')
  ) THEN RAISE EXCEPTION 'Account not found or not authorized' USING ERRCODE='42501'; END IF;
  UPDATE public.financial_accounts SET is_active=p_is_active, updated_at=now() WHERE id=p_account_id;
  INSERT INTO public.activity_logs (actor_user_id,workspace_id,action,entity_type,entity_id,source)
  VALUES (v_user_id,v_workspace_id,CASE WHEN p_is_active THEN 'account.restored' ELSE 'account.archived' END,'financial_account',p_account_id,'web');
END;
$$;

REVOKE ALL ON FUNCTION public.create_financial_account(uuid,text,text,text,text,bigint,text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_financial_account_active(uuid,boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_financial_account(uuid,text,text,text,text,bigint,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_financial_account_active(uuid,boolean) TO authenticated;
