CREATE OR REPLACE FUNCTION public.bot_list_debt_credit_history(
  p_telegram_user_id bigint,
  p_record_type text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, private
SET row_security = off
AS $$
DECLARE
  v_context record;
  v_records jsonb;
BEGIN
  IF p_record_type IS NULL OR p_record_type NOT IN ('debt', 'credit') THEN
    RAISE EXCEPTION 'Invalid debt or credit type' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_context
  FROM private.resolve_telegram_workspace(p_telegram_user_id, false);

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', r.id,
    'record_type', r.record_type,
    'person_name', r.person_name,
    'original_principal_minor', r.original_principal_minor,
    'balance_minor', r.outstanding_minor,
    'currency_code', r.currency_code,
    'description', r.description,
    'opened_on', r.opened_on,
    'due_on', r.due_on,
    'status', r.status
  ) ORDER BY r.updated_at DESC, r.id), '[]'::jsonb)
  INTO v_records
  FROM public.debt_credit_records AS r
  WHERE r.workspace_id = v_context.workspace_id
    AND r.record_type = p_record_type;

  RETURN jsonb_build_object(
    'record_type', p_record_type,
    'currency_code', v_context.preferred_currency,
    'timezone', v_context.workspace_timezone,
    'records', v_records
  );
END;
$$;

REVOKE ALL ON FUNCTION public.bot_list_debt_credit_history(bigint, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bot_list_debt_credit_history(bigint, text) TO service_role;