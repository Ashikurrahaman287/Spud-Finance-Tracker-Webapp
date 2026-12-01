ALTER TABLE public.user_roles
  DROP CONSTRAINT user_roles_role_check;
ALTER TABLE public.user_roles
  ADD CONSTRAINT user_roles_role_check
  CHECK (role IN ('support', 'admin', 'super_admin'));

CREATE OR REPLACE FUNCTION private.has_workspace_role(p_workspace_id uuid, p_roles text[])
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, auth, public
SET row_security = off
AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1
    FROM public.workspace_members AS wm
    WHERE wm.workspace_id = p_workspace_id
      AND wm.user_id = auth.uid()
      AND wm.status = 'active'
      AND wm.role = ANY (p_roles)
  );
$$;

CREATE OR REPLACE FUNCTION private.is_platform_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, auth, public
SET row_security = off
AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1
    FROM public.user_roles AS ur
    WHERE ur.user_id = auth.uid()
      AND ur.revoked_at IS NULL
      AND ur.role IN ('admin', 'super_admin')
  );
$$;

CREATE OR REPLACE FUNCTION private.is_super_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, auth, public
SET row_security = off
AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1
    FROM public.user_roles AS ur
    WHERE ur.user_id = auth.uid()
      AND ur.revoked_at IS NULL
      AND ur.role = 'super_admin'
  );
$$;

CREATE OR REPLACE FUNCTION public.create_workspace(
  p_name text,
  p_workspace_type text DEFAULT 'personal',
  p_timezone text DEFAULT 'UTC',
  p_reporting_currency text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_workspace_id uuid;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = v_user_id) THEN
    RAISE EXCEPTION 'Profile must exist before workspace creation' USING ERRCODE = '23503';
  END IF;
  IF p_workspace_type NOT IN ('personal', 'shared', 'family') THEN
    RAISE EXCEPTION 'Invalid workspace type' USING ERRCODE = '22023';
  END IF;
  IF p_timezone IS NULL OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_timezone_names WHERE name = p_timezone
  ) THEN
    RAISE EXCEPTION 'Invalid IANA timezone' USING ERRCODE = '22023';
  END IF;
  IF p_reporting_currency IS NOT NULL AND p_reporting_currency !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Invalid reporting currency code' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.workspaces (name, workspace_type, created_by, timezone, reporting_currency)
  VALUES (p_name, p_workspace_type, v_user_id, p_timezone, p_reporting_currency)
  RETURNING id INTO v_workspace_id;

  INSERT INTO public.workspace_members (workspace_id, user_id, role, status, joined_at, created_by)
  VALUES (v_workspace_id, v_user_id, 'owner', 'active', now(), v_user_id);

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, v_workspace_id, 'workspace.created', 'workspace', v_workspace_id, 'web');

  RETURN v_workspace_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.invite_workspace_member(
  p_workspace_id uuid,
  p_user_id uuid,
  p_role text DEFAULT 'editor'
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_membership_id uuid;
BEGIN
  IF v_actor IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner']) THEN
    RAISE EXCEPTION 'Workspace owner permission required' USING ERRCODE = '42501';
  END IF;
  IF p_user_id IS NULL OR p_user_id = v_actor THEN
    RAISE EXCEPTION 'Inviting yourself is not allowed' USING ERRCODE = '22023';
  END IF;
  IF p_role NOT IN ('editor', 'viewer') THEN
    RAISE EXCEPTION 'Only editor or viewer invitations are allowed' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.workspace_members (workspace_id, user_id, role, status, created_by)
  VALUES (p_workspace_id, p_user_id, p_role, 'invited', v_actor)
  RETURNING id INTO v_membership_id;

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source, metadata)
  VALUES (v_actor, p_workspace_id, 'workspace.member_invited', 'workspace_member', v_membership_id, 'web',
          jsonb_build_object('role', p_role));

  RETURN v_membership_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.accept_workspace_invite(p_workspace_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  UPDATE public.workspace_members
  SET status = 'active', joined_at = now(), updated_at = now()
  WHERE workspace_id = p_workspace_id
    AND user_id = v_user_id
    AND status = 'invited';

  IF NOT FOUND THEN
    RETURN false;
  END IF;

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, source)
  VALUES (v_user_id, p_workspace_id, 'workspace.invitation_accepted', 'workspace_member', 'web');
  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.set_workspace_member_role(
  p_workspace_id uuid,
  p_user_id uuid,
  p_role text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_actor uuid := auth.uid();
BEGIN
  IF v_actor IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner']) THEN
    RAISE EXCEPTION 'Workspace owner permission required' USING ERRCODE = '42501';
  END IF;
  IF p_user_id = v_actor THEN
    RAISE EXCEPTION 'Owners cannot change their own membership role' USING ERRCODE = '42501';
  END IF;
  IF p_role NOT IN ('editor', 'viewer') THEN
    RAISE EXCEPTION 'Use ownership transfer to grant owner role' USING ERRCODE = '22023';
  END IF;

  UPDATE public.workspace_members
  SET role = p_role, updated_at = now()
  WHERE workspace_id = p_workspace_id
    AND user_id = p_user_id
    AND status IN ('active', 'invited');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Membership not found' USING ERRCODE = 'P0002';
  END IF;

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, source, metadata)
  VALUES (v_actor, p_workspace_id, 'workspace.member_role_changed', 'workspace_member', 'web',
          jsonb_build_object('role', p_role));
END;
$$;

CREATE OR REPLACE FUNCTION public.remove_workspace_member(p_workspace_id uuid, p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_actor uuid := auth.uid();
BEGIN
  IF v_actor IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner']) THEN
    RAISE EXCEPTION 'Workspace owner permission required' USING ERRCODE = '42501';
  END IF;
  IF p_user_id = v_actor THEN
    RAISE EXCEPTION 'Owners cannot revoke their own membership' USING ERRCODE = '42501';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.workspace_members
    WHERE workspace_id = p_workspace_id AND user_id = p_user_id
      AND role = 'owner' AND status = 'active'
  ) THEN
    RAISE EXCEPTION 'Transfer ownership before removing an owner' USING ERRCODE = '42501';
  END IF;

  UPDATE public.workspace_members
  SET status = 'revoked', updated_at = now()
  WHERE workspace_id = p_workspace_id
    AND user_id = p_user_id
    AND status IN ('active', 'invited');
  IF NOT FOUND THEN
    RETURN false;
  END IF;

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, source)
  VALUES (v_actor, p_workspace_id, 'workspace.member_revoked', 'workspace_member', 'web');
  RETURN true;
END;
$$;

CREATE OR REPLACE FUNCTION public.transfer_workspace_ownership(
  p_workspace_id uuid,
  p_new_owner_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_actor uuid := auth.uid();
BEGIN
  IF v_actor IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner']) THEN
    RAISE EXCEPTION 'Workspace owner permission required' USING ERRCODE = '42501';
  END IF;
  IF p_new_owner_id IS NULL OR p_new_owner_id = v_actor THEN
    RAISE EXCEPTION 'Choose another active workspace member' USING ERRCODE = '22023';
  END IF;

  PERFORM 1 FROM public.workspaces WHERE id = p_workspace_id FOR UPDATE;
  IF NOT EXISTS (
    SELECT 1 FROM public.workspace_members
    WHERE workspace_id = p_workspace_id AND user_id = p_new_owner_id
      AND status = 'active' AND role IN ('editor', 'viewer')
    FOR UPDATE
  ) THEN
    RAISE EXCEPTION 'New owner must be an active editor or viewer' USING ERRCODE = '22023';
  END IF;

  UPDATE public.workspace_members
  SET role = 'editor', updated_at = now()
  WHERE workspace_id = p_workspace_id AND user_id = v_actor
    AND role = 'owner' AND status = 'active';
  UPDATE public.workspace_members
  SET role = 'owner', updated_at = now()
  WHERE workspace_id = p_workspace_id AND user_id = p_new_owner_id
    AND status = 'active';

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, source)
  VALUES (v_actor, p_workspace_id, 'workspace.ownership_transferred', 'workspace_member', 'web');
END;
$$;

CREATE OR REPLACE FUNCTION public.post_income_expense(
  p_workspace_id uuid,
  p_account_id uuid,
  p_transaction_type text,
  p_amount_minor bigint,
  p_currency_code text,
  p_transaction_date timestamptz,
  p_description text,
  p_notes text,
  p_idempotency_key text,
  p_splits jsonb,
  p_payment_method_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_transaction_id uuid;
  v_opening_at timestamptz;
  v_split_total numeric;
  v_split_count integer;
  v_splits jsonb := coalesce(p_splits, '[]'::jsonb);
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_transaction_type NOT IN ('income', 'expense') THEN
    RAISE EXCEPTION 'Only income or expense can be posted by this operation' USING ERRCODE = '22023';
  END IF;
  IF p_amount_minor IS NULL OR p_amount_minor < 1 OR p_amount_minor > 9000000000000000 THEN
    RAISE EXCEPTION 'Amount is outside the permitted range' USING ERRCODE = '22003';
  END IF;
  IF p_currency_code !~ '^[A-Z]{3}$' OR p_idempotency_key IS NULL
     OR length(p_idempotency_key) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Invalid currency or idempotency key' USING ERRCODE = '22023';
  END IF;
  IF jsonb_typeof(v_splits) <> 'array' OR jsonb_array_length(v_splits) > 100 THEN
    RAISE EXCEPTION 'Splits must be an array containing at most 100 entries' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_to_recordset(v_splits)
      AS x(category_id uuid, amount_minor bigint, description text, split_order integer)
    WHERE x.category_id IS NULL OR x.amount_minor IS NULL OR x.split_order IS NULL
      OR x.amount_minor < 1 OR x.amount_minor > 9000000000000000 OR x.split_order < 1
  ) THEN
    RAISE EXCEPTION 'Invalid transaction split' USING ERRCODE = '22023';
  END IF;

  SELECT count(*), coalesce(sum(x.amount_minor), 0)
    INTO v_split_count, v_split_total
  FROM jsonb_to_recordset(v_splits)
    AS x(category_id uuid, amount_minor bigint, description text, split_order integer);
  IF v_split_count > 0 AND v_split_total <> p_amount_minor THEN
    RAISE EXCEPTION 'Split amounts must equal transaction amount' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(v_splits)
      AS x(category_id uuid, amount_minor bigint, description text, split_order integer)
    LEFT JOIN public.categories AS c
      ON c.id = x.category_id AND c.workspace_id = p_workspace_id
    WHERE c.id IS NULL OR c.category_type <> p_transaction_type OR NOT c.is_active
  ) THEN
    RAISE EXCEPTION 'Split categories must be active and belong to this workspace and transaction type' USING ERRCODE = '42501';
  END IF;

  SELECT a.opening_at INTO v_opening_at
  FROM public.financial_accounts AS a
  WHERE a.id = p_account_id AND a.workspace_id = p_workspace_id
    AND a.currency_code = p_currency_code AND a.is_active
  FOR KEY SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active account with matching workspace and currency is required' USING ERRCODE = '42501';
  END IF;
  IF coalesce(p_transaction_date, now()) < v_opening_at THEN
    RAISE EXCEPTION 'Transaction date precedes account opening date' USING ERRCODE = '22023';
  END IF;
  IF p_payment_method_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.payment_methods AS pm
    WHERE pm.id = p_payment_method_id AND pm.workspace_id = p_workspace_id AND pm.is_active
  ) THEN
    RAISE EXCEPTION 'Payment method must be active in this workspace' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, notes, idempotency_key, source, payment_method_id
  ) VALUES (
    p_workspace_id, v_user_id, p_transaction_type, p_amount_minor, p_currency_code,
    coalesce(p_transaction_date, now()), coalesce(p_description, ''), p_notes,
    p_idempotency_key, 'web', p_payment_method_id
  ) RETURNING id INTO v_transaction_id;

  INSERT INTO public.transaction_splits (
    transaction_id, workspace_id, category_id, amount_minor, description, split_order
  )
  SELECT v_transaction_id, p_workspace_id, x.category_id, x.amount_minor, x.description, x.split_order
  FROM jsonb_to_recordset(v_splits)
    AS x(category_id uuid, amount_minor bigint, description text, split_order integer);

  INSERT INTO public.account_entries (
    workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code
  ) VALUES (
    p_workspace_id, p_account_id, v_transaction_id, p_transaction_type,
    CASE WHEN p_transaction_type = 'income' THEN p_amount_minor ELSE -p_amount_minor END,
    p_currency_code
  );

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, p_workspace_id, 'transaction.posted', 'transaction', v_transaction_id, 'web');

  RETURN v_transaction_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.post_transfer(
  p_workspace_id uuid,
  p_source_account_id uuid,
  p_destination_account_id uuid,
  p_amount_minor bigint,
  p_transaction_date timestamptz,
  p_description text,
  p_idempotency_key text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_currency text;
  v_source_opening timestamptz;
  v_destination_opening timestamptz;
  v_transaction_id uuid;
  v_transaction_date timestamptz := coalesce(p_transaction_date, now());
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_source_account_id = p_destination_account_id THEN
    RAISE EXCEPTION 'Transfer accounts must be different' USING ERRCODE = '22023';
  END IF;
  IF p_amount_minor IS NULL OR p_amount_minor < 1 OR p_amount_minor > 9000000000000000
     OR p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Invalid transfer amount or idempotency key' USING ERRCODE = '22023';
  END IF;

  SELECT a.currency_code, a.opening_at INTO v_currency, v_source_opening
  FROM public.financial_accounts AS a
  WHERE a.id = p_source_account_id AND a.workspace_id = p_workspace_id AND a.is_active
  FOR KEY SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active source account not found in workspace' USING ERRCODE = '42501';
  END IF;

  SELECT a.opening_at INTO v_destination_opening
  FROM public.financial_accounts AS a
  WHERE a.id = p_destination_account_id AND a.workspace_id = p_workspace_id
    AND a.currency_code = v_currency AND a.is_active
  FOR KEY SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active destination account must share workspace and currency' USING ERRCODE = '42501';
  END IF;
  IF v_transaction_date < v_source_opening OR v_transaction_date < v_destination_opening THEN
    RAISE EXCEPTION 'Transfer date precedes an account opening date' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, idempotency_key, source
  ) VALUES (
    p_workspace_id, v_user_id, 'transfer', p_amount_minor, v_currency,
    v_transaction_date, coalesce(p_description, ''), p_idempotency_key, 'web'
  ) RETURNING id INTO v_transaction_id;

  INSERT INTO public.account_entries (
    workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code
  ) VALUES
    (p_workspace_id, p_source_account_id, v_transaction_id, 'transfer', -p_amount_minor, v_currency),
    (p_workspace_id, p_destination_account_id, v_transaction_id, 'transfer', p_amount_minor, v_currency);

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, p_workspace_id, 'transfer.posted', 'transaction', v_transaction_id, 'web');

  RETURN v_transaction_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.reverse_transaction(
  p_workspace_id uuid,
  p_transaction_id uuid,
  p_reason text,
  p_idempotency_key text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_original public.transactions%ROWTYPE;
  v_reversal_id uuid;
BEGIN
  IF v_user_id IS NULL OR NOT private.has_workspace_role(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Workspace editor permission required' USING ERRCODE = '42501';
  END IF;
  IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
     OR p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'A bounded reversal reason and idempotency key are required' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_original
  FROM public.transactions AS t
  WHERE t.id = p_transaction_id AND t.workspace_id = p_workspace_id
  FOR UPDATE;
  IF NOT FOUND OR v_original.status <> 'posted' OR v_original.reversed_transaction_id IS NOT NULL THEN
    RAISE EXCEPTION 'Posted transaction not found or already reversed' USING ERRCODE = 'P0002';
  END IF;

  INSERT INTO public.transactions (
    workspace_id, created_by, transaction_type, amount_minor, currency_code,
    transaction_date, description, notes, status, idempotency_key, source,
    payment_method_id, reversed_transaction_id, reversal_reason
  ) VALUES (
    p_workspace_id, v_user_id, v_original.transaction_type, v_original.amount_minor,
    v_original.currency_code, now(), left('Reversal: ' || v_original.description, 500),
    p_reason, 'posted', p_idempotency_key, 'web', v_original.payment_method_id,
    v_original.id, p_reason
  ) RETURNING id INTO v_reversal_id;

  INSERT INTO public.transaction_splits (
    transaction_id, workspace_id, category_id, amount_minor, description, split_order
  )
  SELECT v_reversal_id, s.workspace_id, s.category_id, s.amount_minor, s.description, s.split_order
  FROM public.transaction_splits AS s
  WHERE s.transaction_id = v_original.id;

  INSERT INTO public.account_entries (
    workspace_id, account_id, transaction_id, entry_type, amount_minor, currency_code, reversal_of_entry_id
  )
  SELECT e.workspace_id, e.account_id, v_reversal_id, 'reversal', -e.amount_minor, e.currency_code, e.id
  FROM public.account_entries AS e
  WHERE e.transaction_id = v_original.id;

  INSERT INTO public.activity_logs (actor_user_id, workspace_id, action, entity_type, entity_id, source)
  VALUES (v_user_id, p_workspace_id, 'transaction.reversed', 'transaction', v_original.id, 'web');

  RETURN v_reversal_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.record_admin_action(
  p_action text,
  p_target_type text,
  p_target_id uuid,
  p_reason text,
  p_metadata jsonb DEFAULT '{}'::jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public, private
SET row_security = off
AS $$
DECLARE
  v_admin_id uuid := auth.uid();
  v_log_id uuid;
  v_safe_metadata jsonb := coalesce(p_metadata, '{}'::jsonb);
BEGIN
  IF v_admin_id IS NULL OR NOT private.is_platform_admin() THEN
    RAISE EXCEPTION 'Platform administrator permission required' USING ERRCODE = '42501';
  END IF;
  IF p_action IS NULL OR length(p_action) NOT BETWEEN 1 AND 100
     OR p_target_type IS NULL OR length(p_target_type) NOT BETWEEN 1 AND 80
     OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500
     OR jsonb_typeof(v_safe_metadata) <> 'object'
     OR length(v_safe_metadata::text) > 2048 THEN
    RAISE EXCEPTION 'Invalid or oversized admin audit metadata' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.admin_logs (admin_user_id, action, target_type, target_id, reason, metadata)
  VALUES (v_admin_id, p_action, p_target_type, p_target_id, p_reason, v_safe_metadata)
  RETURNING id INTO v_log_id;
  RETURN v_log_id;
END;
$$;

CREATE OR REPLACE FUNCTION private.reject_audit_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, private
AS $$
BEGIN
  RAISE EXCEPTION '% rows are append-only', TG_TABLE_NAME;
END;
$$;

CREATE TRIGGER activity_logs_reject_mutation
  BEFORE UPDATE OR DELETE ON public.activity_logs
  FOR EACH ROW EXECUTE FUNCTION private.reject_audit_mutation();
CREATE TRIGGER admin_logs_reject_mutation
  BEFORE UPDATE OR DELETE ON public.admin_logs
  FOR EACH ROW EXECUTE FUNCTION private.reject_audit_mutation();

REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA private TO authenticated;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA private FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.set_updated_at() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.assert_transaction_integrity(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.assert_transaction_integrity_trigger() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.apply_transaction_reversal() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.guard_transaction_mutation() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reject_ledger_mutation() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.guard_account_opening_balance() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.has_workspace_role(uuid, text[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.is_platform_admin() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.is_super_admin() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.reject_audit_mutation() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.has_workspace_role(uuid, text[]) TO authenticated;
GRANT EXECUTE ON FUNCTION private.is_platform_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION private.is_super_admin() TO authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA private REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

GRANT USAGE ON SCHEMA public TO authenticated;

GRANT SELECT ON public.profiles TO authenticated;
GRANT UPDATE (full_name, avatar_url) ON public.profiles TO authenticated;
GRANT INSERT (id, full_name, avatar_url) ON public.profiles TO authenticated;
GRANT SELECT ON public.user_settings TO authenticated;
GRANT INSERT (user_id, preferred_currency, timezone, date_format, language)
  ON public.user_settings TO authenticated;
GRANT UPDATE (preferred_currency, timezone, date_format, language)
  ON public.user_settings TO authenticated;
GRANT SELECT ON public.workspaces TO authenticated;
GRANT UPDATE (name, timezone, reporting_currency, archived_at)
  ON public.workspaces TO authenticated;
GRANT SELECT ON public.workspace_members TO authenticated;
GRANT SELECT ON public.user_roles TO authenticated;
GRANT SELECT ON public.telegram_accounts TO authenticated;
GRANT SELECT ON public.categories TO authenticated;
GRANT INSERT (workspace_id, parent_id, name, category_type, icon, color)
  ON public.categories TO authenticated;
GRANT UPDATE (name, icon, color, is_active) ON public.categories TO authenticated;
GRANT SELECT ON public.financial_accounts TO authenticated;
GRANT INSERT (workspace_id, name, account_type, account_class, currency_code,
              opening_balance_minor, opening_at, description)
  ON public.financial_accounts TO authenticated;
GRANT UPDATE (name, is_active, description) ON public.financial_accounts TO authenticated;
GRANT SELECT ON public.payment_methods TO authenticated;
GRANT INSERT (workspace_id, account_id, label, method_type, is_active)
  ON public.payment_methods TO authenticated;
GRANT UPDATE (account_id, label, method_type, is_active) ON public.payment_methods TO authenticated;
GRANT SELECT ON public.transactions, public.transaction_splits, public.account_entries TO authenticated;
GRANT SELECT, UPDATE (read_at, dismissed_at) ON public.notifications TO authenticated;
GRANT SELECT ON public.activity_logs, public.admin_logs TO authenticated;

CREATE POLICY profiles_select_self
  ON public.profiles FOR SELECT TO authenticated
  USING (id = (SELECT auth.uid()));
CREATE POLICY profiles_insert_self
  ON public.profiles FOR INSERT TO authenticated
  WITH CHECK (id = (SELECT auth.uid()));
CREATE POLICY profiles_update_self
  ON public.profiles FOR UPDATE TO authenticated
  USING (id = (SELECT auth.uid()))
  WITH CHECK (id = (SELECT auth.uid()));

CREATE POLICY user_settings_select_self
  ON public.user_settings FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));
CREATE POLICY user_settings_insert_self
  ON public.user_settings FOR INSERT TO authenticated
  WITH CHECK (user_id = (SELECT auth.uid()));
CREATE POLICY user_settings_update_self
  ON public.user_settings FOR UPDATE TO authenticated
  USING (user_id = (SELECT auth.uid()))
  WITH CHECK (user_id = (SELECT auth.uid()));

CREATE POLICY workspaces_select_members
  ON public.workspaces FOR SELECT TO authenticated
  USING (private.has_workspace_role(id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY workspaces_update_owner
  ON public.workspaces FOR UPDATE TO authenticated
  USING (private.has_workspace_role(id, ARRAY['owner']))
  WITH CHECK (private.has_workspace_role(id, ARRAY['owner']));

CREATE POLICY workspace_members_select_authorized
  ON public.workspace_members FOR SELECT TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR private.has_workspace_role(workspace_id, ARRAY['owner', 'editor', 'viewer'])
  );

CREATE POLICY user_roles_select_self_or_admin
  ON public.user_roles FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()) OR private.is_platform_admin());

CREATE POLICY telegram_accounts_select_self
  ON public.telegram_accounts FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));

CREATE POLICY categories_select_members
  ON public.categories FOR SELECT TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY categories_insert_editors
  ON public.categories FOR INSERT TO authenticated
  WITH CHECK (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor']));
CREATE POLICY categories_update_editors
  ON public.categories FOR UPDATE TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor']));

CREATE POLICY financial_accounts_select_members
  ON public.financial_accounts FOR SELECT TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY financial_accounts_insert_editors
  ON public.financial_accounts FOR INSERT TO authenticated
  WITH CHECK (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor']));
CREATE POLICY financial_accounts_update_editors
  ON public.financial_accounts FOR UPDATE TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor']));

CREATE POLICY payment_methods_select_members
  ON public.payment_methods FOR SELECT TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY payment_methods_insert_editors
  ON public.payment_methods FOR INSERT TO authenticated
  WITH CHECK (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor']));
CREATE POLICY payment_methods_update_editors
  ON public.payment_methods FOR UPDATE TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor']));

CREATE POLICY transactions_select_members
  ON public.transactions FOR SELECT TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY transaction_splits_select_members
  ON public.transaction_splits FOR SELECT TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY account_entries_select_members
  ON public.account_entries FOR SELECT TO authenticated
  USING (private.has_workspace_role(workspace_id, ARRAY['owner', 'editor', 'viewer']));

CREATE POLICY notifications_select_self
  ON public.notifications FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));
CREATE POLICY notifications_update_self
  ON public.notifications FOR UPDATE TO authenticated
  USING (user_id = (SELECT auth.uid()))
  WITH CHECK (user_id = (SELECT auth.uid()));

CREATE POLICY activity_logs_select_actor
  ON public.activity_logs FOR SELECT TO authenticated
  USING (actor_user_id = (SELECT auth.uid()));
CREATE POLICY admin_logs_select_admin
  ON public.admin_logs FOR SELECT TO authenticated
  USING (private.is_platform_admin());

REVOKE ALL ON FUNCTION public.create_workspace(text, text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.invite_workspace_member(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.accept_workspace_invite(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.set_workspace_member_role(uuid, uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.remove_workspace_member(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.transfer_workspace_ownership(uuid, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.post_income_expense(uuid, uuid, text, bigint, text, timestamptz, text, text, text, jsonb, uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.post_transfer(uuid, uuid, uuid, bigint, timestamptz, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.reverse_transaction(uuid, uuid, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.record_admin_action(text, text, uuid, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_workspace(text, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.invite_workspace_member(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accept_workspace_invite(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_workspace_member_role(uuid, uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_workspace_member(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.transfer_workspace_ownership(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.post_income_expense(uuid, uuid, text, bigint, text, timestamptz, text, text, text, jsonb, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.post_transfer(uuid, uuid, uuid, bigint, timestamptz, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.reverse_transaction(uuid, uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_admin_action(text, text, uuid, text, jsonb) TO authenticated;
