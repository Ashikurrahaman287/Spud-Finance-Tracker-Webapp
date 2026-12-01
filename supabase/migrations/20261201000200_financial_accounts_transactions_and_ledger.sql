CREATE TABLE public.financial_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 100),
  account_type text NOT NULL CHECK (
    account_type IN ('cash', 'bank', 'mobile_wallet', 'credit_card', 'savings', 'other_asset', 'liability')
  ),
  account_class text NOT NULL CHECK (account_class IN ('asset', 'liability')),
  currency_code text NOT NULL CHECK (currency_code ~ '^[A-Z]{3}$'),
  opening_balance_minor bigint NOT NULL DEFAULT 0
    CHECK (opening_balance_minor BETWEEN -9000000000000000 AND 9000000000000000),
  opening_at timestamptz NOT NULL DEFAULT now(),
  is_active boolean NOT NULL DEFAULT true,
  description text CHECK (description IS NULL OR length(description) <= 500),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (id, workspace_id),
  UNIQUE (id, workspace_id, currency_code),
  CHECK (
    (account_type IN ('credit_card', 'liability') AND account_class = 'liability')
    OR (account_type NOT IN ('credit_card', 'liability') AND account_class = 'asset')
  )
);
CREATE INDEX financial_accounts_workspace_active_idx
  ON public.financial_accounts (workspace_id, is_active, created_at DESC);

CREATE TABLE public.payment_methods (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  account_id uuid,
  label text NOT NULL CHECK (length(btrim(label)) BETWEEN 1 AND 80),
  method_type text NOT NULL
    CHECK (method_type IN ('cash', 'card', 'bank_transfer', 'mobile_wallet', 'other')),
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (id, workspace_id),
  FOREIGN KEY (account_id, workspace_id)
    REFERENCES public.financial_accounts (id, workspace_id) ON DELETE RESTRICT
);
CREATE INDEX payment_methods_workspace_active_idx
  ON public.payment_methods (workspace_id, is_active, label);
CREATE INDEX payment_methods_account_workspace_idx
  ON public.payment_methods (account_id, workspace_id)
  WHERE account_id IS NOT NULL;

CREATE TABLE public.transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  created_by uuid REFERENCES public.profiles (id) ON DELETE SET NULL,
  transaction_type text NOT NULL CHECK (transaction_type IN ('income', 'expense', 'transfer')),
  amount_minor bigint NOT NULL CHECK (amount_minor BETWEEN 1 AND 9000000000000000),
  currency_code text NOT NULL CHECK (currency_code ~ '^[A-Z]{3}$'),
  transaction_date timestamptz NOT NULL DEFAULT now(),
  description text NOT NULL DEFAULT '' CHECK (length(description) <= 500),
  notes text CHECK (notes IS NULL OR length(notes) <= 2000),
  status text NOT NULL DEFAULT 'posted' CHECK (status IN ('posted', 'reversed', 'voided')),
  idempotency_key text NOT NULL CHECK (length(idempotency_key) BETWEEN 1 AND 200),
  source text NOT NULL DEFAULT 'web'
    CHECK (source IN ('web', 'telegram', 'import', 'admin_correction')),
  external_reference text CHECK (external_reference IS NULL OR length(external_reference) <= 200),
  payment_method_id uuid,
  reversed_transaction_id uuid,
  reversal_reason text CHECK (reversal_reason IS NULL OR length(btrim(reversal_reason)) <= 500),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (id, workspace_id),
  UNIQUE (id, workspace_id, currency_code),
  UNIQUE (workspace_id, source, idempotency_key),
  FOREIGN KEY (payment_method_id, workspace_id)
    REFERENCES public.payment_methods (id, workspace_id) ON DELETE RESTRICT,
  FOREIGN KEY (reversed_transaction_id, workspace_id)
    REFERENCES public.transactions (id, workspace_id) ON DELETE RESTRICT
    DEFERRABLE INITIALLY DEFERRED,
  CHECK (reversed_transaction_id IS NULL OR (status = 'posted' AND reversal_reason IS NOT NULL)),
  CHECK (reversed_transaction_id IS NULL OR reversed_transaction_id <> id)
);
CREATE UNIQUE INDEX transactions_external_reference_idx
  ON public.transactions (workspace_id, source, external_reference)
  WHERE external_reference IS NOT NULL;
CREATE INDEX transactions_workspace_date_idx
  ON public.transactions (workspace_id, transaction_date DESC, id DESC);
CREATE INDEX transactions_created_by_idx
  ON public.transactions (created_by)
  WHERE created_by IS NOT NULL;
CREATE INDEX transactions_reversed_transaction_idx
  ON public.transactions (reversed_transaction_id)
  WHERE reversed_transaction_id IS NOT NULL;

CREATE TABLE public.transaction_splits (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id uuid NOT NULL,
  workspace_id uuid NOT NULL,
  category_id uuid NOT NULL,
  amount_minor bigint NOT NULL CHECK (amount_minor BETWEEN 1 AND 9000000000000000),
  description text CHECK (description IS NULL OR length(description) <= 300),
  split_order integer NOT NULL DEFAULT 1 CHECK (split_order > 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (transaction_id, split_order),
  FOREIGN KEY (transaction_id, workspace_id)
    REFERENCES public.transactions (id, workspace_id) ON DELETE RESTRICT,
  FOREIGN KEY (category_id, workspace_id)
    REFERENCES public.categories (id, workspace_id) ON DELETE RESTRICT
);
CREATE INDEX transaction_splits_workspace_category_transaction_idx
  ON public.transaction_splits (workspace_id, category_id, transaction_id);
CREATE INDEX transaction_splits_transaction_workspace_idx
  ON public.transaction_splits (transaction_id, workspace_id);

CREATE TABLE public.account_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id uuid NOT NULL,
  account_id uuid NOT NULL,
  transaction_id uuid NOT NULL,
  entry_type text NOT NULL CHECK (entry_type IN ('income', 'expense', 'transfer', 'reversal')),
  amount_minor bigint NOT NULL
    CHECK (amount_minor BETWEEN -9000000000000000 AND 9000000000000000 AND amount_minor <> 0),
  currency_code text NOT NULL CHECK (currency_code ~ '^[A-Z]{3}$'),
  created_at timestamptz NOT NULL DEFAULT now(),
  reversal_of_entry_id uuid,
  UNIQUE (id, workspace_id, account_id, currency_code),
  UNIQUE (transaction_id, account_id),
  FOREIGN KEY (account_id, workspace_id, currency_code)
    REFERENCES public.financial_accounts (id, workspace_id, currency_code) ON DELETE RESTRICT,
  FOREIGN KEY (transaction_id, workspace_id, currency_code)
    REFERENCES public.transactions (id, workspace_id, currency_code) ON DELETE RESTRICT,
  FOREIGN KEY (reversal_of_entry_id, workspace_id, account_id, currency_code)
    REFERENCES public.account_entries (id, workspace_id, account_id, currency_code) ON DELETE RESTRICT,
  CHECK ((entry_type = 'reversal') = (reversal_of_entry_id IS NOT NULL))
);
CREATE UNIQUE INDEX account_entries_reverse_once_idx
  ON public.account_entries (reversal_of_entry_id)
  WHERE reversal_of_entry_id IS NOT NULL;
CREATE INDEX account_entries_workspace_account_created_idx
  ON public.account_entries (workspace_id, account_id, created_at, id);
CREATE INDEX account_entries_transaction_workspace_idx
  ON public.account_entries (transaction_id, workspace_id);

COMMENT ON TABLE public.account_entries IS
  'Append-only signed economic ledger. Positive improves account economic position; liabilities use negative balances.';
COMMENT ON COLUMN public.financial_accounts.opening_balance_minor IS
  'Signed economic opening balance in integer minor units; liabilities are negative when owed.';
COMMENT ON COLUMN public.transactions.amount_minor IS
  'Positive magnitude in integer minor units. Movement direction is stored in account_entries.';

CREATE TABLE public.bot_updates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  telegram_update_id bigint NOT NULL UNIQUE CHECK (telegram_update_id > 0),
  telegram_user_id bigint CHECK (telegram_user_id IS NULL OR telegram_user_id > 0),
  workspace_id uuid REFERENCES public.workspaces (id) ON DELETE RESTRICT,
  update_type text NOT NULL CHECK (length(update_type) BETWEEN 1 AND 80),
  processing_status text NOT NULL DEFAULT 'received'
    CHECK (processing_status IN ('received', 'processing', 'awaiting_confirmation', 'processed', 'failed', 'rejected')),
  processed_at timestamptz,
  result_transaction_id uuid,
  attempt_count smallint NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  safe_error_code text CHECK (safe_error_code IS NULL OR length(safe_error_code) <= 100),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (result_transaction_id IS NULL OR workspace_id IS NOT NULL),
  FOREIGN KEY (result_transaction_id, workspace_id)
    REFERENCES public.transactions (id, workspace_id) ON DELETE RESTRICT
);
CREATE INDEX bot_updates_status_created_idx ON public.bot_updates (processing_status, created_at);
CREATE INDEX bot_updates_telegram_user_created_idx
  ON public.bot_updates (telegram_user_id, created_at DESC)
  WHERE telegram_user_id IS NOT NULL;

CREATE TABLE public.bot_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bot_update_id uuid REFERENCES public.bot_updates (id) ON DELETE RESTRICT,
  telegram_user_id bigint CHECK (telegram_user_id IS NULL OR telegram_user_id > 0),
  event_type text NOT NULL CHECK (length(event_type) BETWEEN 1 AND 80),
  status text NOT NULL CHECK (status IN ('received', 'parsed', 'awaiting_confirmation', 'committed', 'rejected', 'failed')),
  correlation_id text CHECK (correlation_id IS NULL OR length(correlation_id) <= 128),
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(metadata) = 'object'),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX bot_events_update_created_idx ON public.bot_events (bot_update_id, created_at);
CREATE INDEX bot_events_created_idx ON public.bot_events (created_at DESC, id DESC);

CREATE TRIGGER financial_accounts_set_updated_at
  BEFORE UPDATE ON public.financial_accounts
  FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER payment_methods_set_updated_at
  BEFORE UPDATE ON public.payment_methods
  FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
