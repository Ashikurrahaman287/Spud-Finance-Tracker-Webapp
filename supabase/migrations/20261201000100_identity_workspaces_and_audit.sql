CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC;
REVOKE ALL ON SCHEMA private FROM anon, authenticated;

CREATE OR REPLACE FUNCTION private.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, private
AS $$
BEGIN
  NEW.updated_at := pg_catalog.now();
  RETURN NEW;
END;
$$;

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  full_name text CHECK (full_name IS NULL OR (length(full_name) <= 120 AND btrim(full_name) <> '')),
  avatar_url text CHECK (avatar_url IS NULL OR length(avatar_url) <= 2048),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'deletion_pending')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.user_settings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL UNIQUE REFERENCES public.profiles (id) ON DELETE CASCADE,
  preferred_currency text NOT NULL CHECK (preferred_currency ~ '^[A-Z]{3}$'),
  timezone text NOT NULL DEFAULT 'UTC' CHECK (length(timezone) BETWEEN 1 AND 100),
  date_format text NOT NULL DEFAULT 'iso' CHECK (date_format IN ('iso', 'dmy', 'mdy')),
  language text NOT NULL DEFAULT 'en' CHECK (length(language) BETWEEN 2 AND 20),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.workspaces (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  workspace_type text NOT NULL DEFAULT 'personal'
    CHECK (workspace_type IN ('personal', 'shared', 'family')),
  created_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  timezone text NOT NULL DEFAULT 'UTC' CHECK (length(timezone) BETWEEN 1 AND 100),
  reporting_currency text CHECK (reporting_currency IS NULL OR reporting_currency ~ '^[A-Z]{3}$'),
  archived_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (id, created_by)
);

CREATE TABLE public.workspace_members (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  role text NOT NULL CHECK (role IN ('owner', 'editor', 'viewer')),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'invited', 'revoked')),
  joined_at timestamptz,
  created_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (workspace_id, user_id)
);

CREATE UNIQUE INDEX workspace_members_one_active_owner_idx
  ON public.workspace_members (workspace_id)
  WHERE role = 'owner' AND status = 'active';
CREATE INDEX workspace_members_user_status_workspace_idx
  ON public.workspace_members (user_id, status, workspace_id);
CREATE INDEX workspaces_created_by_idx ON public.workspaces (created_by);

CREATE TABLE public.user_roles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  role text NOT NULL CHECK (role IN ('admin', 'support')),
  granted_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
  created_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  CHECK (revoked_at IS NULL OR revoked_at >= created_at)
);
CREATE UNIQUE INDEX user_roles_one_active_role_idx
  ON public.user_roles (user_id, role)
  WHERE revoked_at IS NULL;
CREATE INDEX user_roles_role_active_idx ON public.user_roles (role) WHERE revoked_at IS NULL;

CREATE TABLE public.telegram_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE RESTRICT,
  telegram_user_id bigint NOT NULL UNIQUE CHECK (telegram_user_id > 0),
  telegram_username text CHECK (telegram_username IS NULL OR length(telegram_username) <= 64),
  first_name text CHECK (first_name IS NULL OR length(first_name) <= 128),
  linked_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'unlinked')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX telegram_accounts_user_status_idx ON public.telegram_accounts (user_id, status);

CREATE TABLE public.categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  parent_id uuid,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
  category_type text NOT NULL CHECK (category_type IN ('income', 'expense')),
  icon text CHECK (icon IS NULL OR length(icon) <= 64),
  color text CHECK (color IS NULL OR color ~ '^#[0-9A-Fa-f]{6}$'),
  is_system boolean NOT NULL DEFAULT false,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (id, workspace_id),
  FOREIGN KEY (parent_id, workspace_id)
    REFERENCES public.categories (id, workspace_id) ON DELETE RESTRICT
);
CREATE UNIQUE INDEX categories_active_name_type_idx
  ON public.categories (workspace_id, category_type, lower(name))
  WHERE is_active;
CREATE INDEX categories_workspace_type_active_idx
  ON public.categories (workspace_id, category_type, is_active);

CREATE TABLE public.notifications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles (id) ON DELETE CASCADE,
  workspace_id uuid REFERENCES public.workspaces (id) ON DELETE SET NULL,
  notification_type text NOT NULL CHECK (length(notification_type) BETWEEN 1 AND 80),
  payload jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(payload) = 'object'),
  read_at timestamptz,
  dismissed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX notifications_user_created_idx ON public.notifications (user_id, created_at DESC, id DESC);
CREATE INDEX notifications_workspace_created_idx
  ON public.notifications (workspace_id, created_at DESC)
  WHERE workspace_id IS NOT NULL;

CREATE TABLE public.activity_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_user_id uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  workspace_id uuid REFERENCES public.workspaces (id) ON DELETE SET NULL,
  action text NOT NULL CHECK (length(action) BETWEEN 1 AND 100),
  entity_type text CHECK (entity_type IS NULL OR length(entity_type) <= 80),
  entity_id uuid,
  source text NOT NULL CHECK (source IN ('web', 'telegram', 'system', 'admin')),
  request_id text CHECK (request_id IS NULL OR length(request_id) <= 128),
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX activity_logs_workspace_created_idx
  ON public.activity_logs (workspace_id, created_at DESC, id DESC)
  WHERE workspace_id IS NOT NULL;
CREATE INDEX activity_logs_actor_created_idx
  ON public.activity_logs (actor_user_id, created_at DESC, id DESC)
  WHERE actor_user_id IS NOT NULL;

CREATE TABLE public.admin_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  admin_user_id uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  action text NOT NULL CHECK (length(action) BETWEEN 1 AND 100),
  target_type text NOT NULL CHECK (length(target_type) BETWEEN 1 AND 80),
  target_id uuid,
  reason text NOT NULL CHECK (length(btrim(reason)) BETWEEN 1 AND 500),
  request_id text CHECK (request_id IS NULL OR length(request_id) <= 128),
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX admin_logs_created_idx ON public.admin_logs (created_at DESC, id DESC);
CREATE INDEX admin_logs_target_idx ON public.admin_logs (target_type, target_id, created_at DESC);

CREATE TRIGGER profiles_set_updated_at
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER user_settings_set_updated_at
  BEFORE UPDATE ON public.user_settings
  FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER workspaces_set_updated_at
  BEFORE UPDATE ON public.workspaces
  FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER workspace_members_set_updated_at
  BEFORE UPDATE ON public.workspace_members
  FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER telegram_accounts_set_updated_at
  BEFORE UPDATE ON public.telegram_accounts
  FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER categories_set_updated_at
  BEFORE UPDATE ON public.categories
  FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
