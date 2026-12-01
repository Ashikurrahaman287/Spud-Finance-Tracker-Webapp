ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS onboarding_status text NOT NULL DEFAULT 'pending'
    CHECK (onboarding_status IN ('pending', 'in_progress', 'completed')),
  ADD COLUMN IF NOT EXISTS onboarding_completed_at timestamptz;

ALTER TABLE public.user_settings
  ALTER COLUMN preferred_currency SET DEFAULT 'BDT',
  ALTER COLUMN timezone SET DEFAULT 'Asia/Dhaka';

UPDATE public.user_settings
SET preferred_currency = 'BDT', timezone = 'Asia/Dhaka'
WHERE preferred_currency = 'USD' AND timezone = 'UTC';

CREATE OR REPLACE FUNCTION public.initialize_default_workspace(
  p_workspace_name text DEFAULT 'My Finance',
  p_currency text DEFAULT 'BDT',
  p_timezone text DEFAULT 'Asia/Dhaka',
  p_language text DEFAULT 'en'
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, public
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
    RAISE EXCEPTION 'Telegram-provisioned profile required' USING ERRCODE = '23503';
  END IF;
  IF p_workspace_name IS NULL OR length(btrim(p_workspace_name)) NOT BETWEEN 1 AND 120
     OR p_currency IS NULL OR p_currency !~ '^[A-Z]{3}$'
     OR p_timezone IS NULL OR NOT EXISTS (SELECT 1 FROM pg_timezone_names WHERE name = p_timezone)
     OR p_language NOT IN ('en', 'bn') THEN
    RAISE EXCEPTION 'Invalid onboarding preferences' USING ERRCODE = '22023';
  END IF;

  SELECT wm.workspace_id INTO v_workspace_id
  FROM public.workspace_members wm
  WHERE wm.user_id = v_user_id AND wm.status = 'active'
  LIMIT 1;

  IF v_workspace_id IS NULL THEN
    INSERT INTO public.workspaces (name, workspace_type, created_by, timezone, reporting_currency)
    VALUES (btrim(p_workspace_name), 'personal', v_user_id, p_timezone, p_currency)
    RETURNING id INTO v_workspace_id;

    INSERT INTO public.workspace_members (workspace_id, user_id, role, status, joined_at, created_by)
    VALUES (v_workspace_id, v_user_id, 'owner', 'active', now(), v_user_id);
  END IF;

  INSERT INTO public.user_settings (user_id, preferred_currency, timezone, language)
  VALUES (v_user_id, p_currency, p_timezone, p_language)
  ON CONFLICT (user_id) DO UPDATE
  SET preferred_currency = EXCLUDED.preferred_currency,
      timezone = EXCLUDED.timezone,
      language = EXCLUDED.language,
      updated_at = now();

  UPDATE public.profiles
  SET onboarding_status = 'in_progress', updated_at = now()
  WHERE id = v_user_id;

  RETURN v_workspace_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.complete_onboarding(
  p_full_name text,
  p_workspace_name text,
  p_currency text,
  p_timezone text,
  p_language text
)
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
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_full_name IS NULL OR length(btrim(p_full_name)) NOT BETWEEN 2 AND 120
     OR p_workspace_name IS NULL OR length(btrim(p_workspace_name)) NOT BETWEEN 1 AND 120
     OR p_currency IS NULL OR p_currency !~ '^[A-Z]{3}$'
     OR p_timezone IS NULL OR NOT EXISTS (SELECT 1 FROM pg_timezone_names WHERE name = p_timezone)
     OR p_language NOT IN ('en', 'bn') THEN
    RAISE EXCEPTION 'Invalid onboarding values' USING ERRCODE = '22023';
  END IF;

  SELECT wm.workspace_id INTO v_workspace_id
  FROM public.workspace_members wm
  WHERE wm.user_id = v_user_id AND wm.status = 'active' AND wm.role = 'owner'
  LIMIT 1;
  IF v_workspace_id IS NULL THEN
    RAISE EXCEPTION 'Initialize the default workspace first' USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.profiles
  SET full_name = btrim(p_full_name), onboarding_status = 'completed', onboarding_completed_at = now(), updated_at = now()
  WHERE id = v_user_id;

  UPDATE public.user_settings
  SET preferred_currency = p_currency, timezone = p_timezone, language = p_language, updated_at = now()
  WHERE user_id = v_user_id;

  UPDATE public.workspaces
  SET name = btrim(p_workspace_name), timezone = p_timezone, reporting_currency = p_currency, updated_at = now()
  WHERE id = v_workspace_id;
END;
$$;

REVOKE ALL ON FUNCTION public.initialize_default_workspace(text, text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.complete_onboarding(text, text, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.initialize_default_workspace(text, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.complete_onboarding(text, text, text, text, text) TO authenticated;
