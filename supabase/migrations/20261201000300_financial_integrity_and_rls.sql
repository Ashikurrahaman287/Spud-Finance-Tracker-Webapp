CREATE OR REPLACE FUNCTION private.assert_transaction_integrity(p_transaction_id uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = pg_catalog, public, private
AS $$
DECLARE
  v_tx public.transactions%ROWTYPE;
  v_original public.transactions%ROWTYPE;
  v_split_count bigint;
  v_split_total numeric;
  v_entry_count bigint;
  v_positive_count bigint;
  v_negative_count bigint;
  v_entry_total numeric;
  v_max_positive bigint;
  v_min_negative bigint;
  v_original_entry_count bigint;
BEGIN
  SELECT * INTO v_tx
  FROM public.transactions
  WHERE id = p_transaction_id;

  IF NOT FOUND THEN
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.account_entries AS e
    JOIN public.financial_accounts AS a
      ON a.id = e.account_id AND a.workspace_id = e.workspace_id
    WHERE e.transaction_id = v_tx.id
      AND v_tx.transaction_date < a.opening_at
  ) THEN
    RAISE EXCEPTION 'Transaction % predates an account opening date', v_tx.id;
  END IF;

  SELECT count(*), coalesce(sum(amount_minor), 0)
    INTO v_split_count, v_split_total
  FROM public.transaction_splits
  WHERE transaction_id = v_tx.id;

  SELECT count(*),
         count(*) FILTER (WHERE amount_minor > 0),
         count(*) FILTER (WHERE amount_minor < 0),
         coalesce(sum(amount_minor), 0),
         max(amount_minor) FILTER (WHERE amount_minor > 0),
         min(amount_minor) FILTER (WHERE amount_minor < 0)
    INTO v_entry_count, v_positive_count, v_negative_count,
         v_entry_total, v_max_positive, v_min_negative
  FROM public.account_entries
  WHERE transaction_id = v_tx.id;

  IF v_tx.status = 'voided' THEN
    IF v_split_count <> 0 OR v_entry_count <> 0 THEN
      RAISE EXCEPTION 'Voided transaction % cannot have splits or account entries', v_tx.id;
    END IF;
    RETURN;
  END IF;

  IF v_split_count > 0 THEN
    IF v_tx.transaction_type = 'transfer' THEN
      RAISE EXCEPTION 'Transfer transaction % cannot have category splits', v_tx.id;
    END IF;
    IF v_split_total <> v_tx.amount_minor THEN
      RAISE EXCEPTION 'Transaction % split total (%) does not equal transaction amount (%)',
        v_tx.id, v_split_total, v_tx.amount_minor;
    END IF;
    IF EXISTS (
      SELECT 1
      FROM public.transaction_splits AS s
      JOIN public.categories AS c ON c.id = s.category_id AND c.workspace_id = s.workspace_id
      WHERE s.transaction_id = v_tx.id
        AND c.category_type <> v_tx.transaction_type
    ) THEN
      RAISE EXCEPTION 'Transaction % has a category with the wrong type', v_tx.id;
    END IF;
  END IF;

  IF v_tx.reversed_transaction_id IS NOT NULL THEN
    SELECT * INTO v_original
    FROM public.transactions
    WHERE id = v_tx.reversed_transaction_id
      AND workspace_id = v_tx.workspace_id;

    IF NOT FOUND
       OR v_original.status <> 'reversed'
       OR v_original.transaction_type <> v_tx.transaction_type
       OR v_original.amount_minor <> v_tx.amount_minor
       OR v_original.currency_code <> v_tx.currency_code THEN
      RAISE EXCEPTION 'Reversal transaction % does not match a reversed original', v_tx.id;
    END IF;

    IF EXISTS (
      SELECT category_id, amount_minor
      FROM public.transaction_splits
      WHERE transaction_id = v_original.id
      EXCEPT
      SELECT category_id, amount_minor
      FROM public.transaction_splits
      WHERE transaction_id = v_tx.id
    ) OR EXISTS (
      SELECT category_id, amount_minor
      FROM public.transaction_splits
      WHERE transaction_id = v_tx.id
      EXCEPT
      SELECT category_id, amount_minor
      FROM public.transaction_splits
      WHERE transaction_id = v_original.id
    ) THEN
      RAISE EXCEPTION 'Reversal transaction % must mirror original category splits', v_tx.id;
    END IF;

    SELECT count(*) INTO v_original_entry_count
    FROM public.account_entries
    WHERE transaction_id = v_original.id;

    IF v_original_entry_count = 0 OR v_entry_count <> v_original_entry_count THEN
      RAISE EXCEPTION 'Reversal transaction % must reverse every original account entry', v_tx.id;
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.account_entries AS reversal_entry
      JOIN public.account_entries AS original_entry
        ON original_entry.id = reversal_entry.reversal_of_entry_id
      WHERE reversal_entry.transaction_id = v_tx.id
        AND (reversal_entry.entry_type <> 'reversal'
          OR reversal_entry.amount_minor <> -original_entry.amount_minor)
    ) OR EXISTS (
      SELECT 1
      FROM public.account_entries AS original_entry
      WHERE original_entry.transaction_id = v_original.id
        AND NOT EXISTS (
          SELECT 1
          FROM public.account_entries AS reversal_entry
          WHERE reversal_entry.transaction_id = v_tx.id
            AND reversal_entry.reversal_of_entry_id = original_entry.id
        )
    ) THEN
      RAISE EXCEPTION 'Reversal transaction % contains an incorrect ledger reversal', v_tx.id;
    END IF;

    RETURN;
  END IF;

  IF v_tx.status = 'reversed' AND NOT EXISTS (
    SELECT 1 FROM public.transactions AS reversal
    WHERE reversal.reversed_transaction_id = v_tx.id
  ) THEN
    RAISE EXCEPTION 'Transaction % cannot be marked reversed without a linked reversal', v_tx.id;
  END IF;

  CASE v_tx.transaction_type
    WHEN 'income' THEN
      IF v_entry_count <> 1 OR v_positive_count <> 1 OR v_negative_count <> 0
         OR v_entry_total <> v_tx.amount_minor
         OR EXISTS (SELECT 1 FROM public.account_entries WHERE transaction_id = v_tx.id AND entry_type <> 'income') THEN
        RAISE EXCEPTION 'Income transaction % must have one positive matching account entry', v_tx.id;
      END IF;
    WHEN 'expense' THEN
      IF v_entry_count <> 1 OR v_positive_count <> 0 OR v_negative_count <> 1
         OR v_entry_total <> -v_tx.amount_minor
         OR EXISTS (SELECT 1 FROM public.account_entries WHERE transaction_id = v_tx.id AND entry_type <> 'expense') THEN
        RAISE EXCEPTION 'Expense transaction % must have one negative matching account entry', v_tx.id;
      END IF;
    WHEN 'transfer' THEN
      IF v_split_count <> 0 OR v_entry_count <> 2
         OR v_positive_count <> 1 OR v_negative_count <> 1
         OR v_entry_total <> 0
         OR v_max_positive <> v_tx.amount_minor
         OR v_min_negative <> -v_tx.amount_minor
         OR EXISTS (SELECT 1 FROM public.account_entries WHERE transaction_id = v_tx.id AND entry_type <> 'transfer') THEN
        RAISE EXCEPTION 'Transfer transaction % must have equal and opposite same-currency account entries', v_tx.id;
      END IF;
  END CASE;
END;
$$;

CREATE OR REPLACE FUNCTION private.assert_transaction_integrity_trigger()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, private
AS $$
DECLARE
  v_transaction_id uuid;
BEGIN
  IF TG_TABLE_NAME = 'transactions' THEN
    IF TG_OP = 'DELETE' THEN
      v_transaction_id := OLD.id;
    ELSE
      v_transaction_id := NEW.id;
    END IF;
  ELSIF TG_OP = 'DELETE' THEN
    v_transaction_id := OLD.transaction_id;
  ELSE
    v_transaction_id := NEW.transaction_id;
  END IF;

  PERFORM private.assert_transaction_integrity(v_transaction_id);
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION private.apply_transaction_reversal()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, private
AS $$
DECLARE
  v_original public.transactions%ROWTYPE;
BEGIN
  IF NEW.reversed_transaction_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT * INTO v_original
  FROM public.transactions
  WHERE id = NEW.reversed_transaction_id
    AND workspace_id = NEW.workspace_id
  FOR UPDATE;

  IF NOT FOUND
     OR v_original.status <> 'posted'
     OR v_original.reversed_transaction_id IS NOT NULL
     OR v_original.transaction_type <> NEW.transaction_type
     OR v_original.amount_minor <> NEW.amount_minor
     OR v_original.currency_code <> NEW.currency_code THEN
    RAISE EXCEPTION 'Reversal transaction % does not match an eligible posted transaction', NEW.id;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.account_entries WHERE transaction_id = v_original.id
  ) THEN
    RAISE EXCEPTION 'Cannot reverse transaction % without posted account entries', v_original.id;
  END IF;

  UPDATE public.transactions
  SET status = 'reversed', updated_at = now()
  WHERE id = v_original.id;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION private.guard_transaction_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, private
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Transactions are append-only; use a linked reversal';
  END IF;

  IF OLD.status = 'posted'
     AND NEW.status = 'reversed'
     AND (to_jsonb(NEW) - ARRAY['status', 'updated_at']) = (to_jsonb(OLD) - ARRAY['status', 'updated_at'])
     AND EXISTS (
       SELECT 1 FROM public.transactions AS reversal
       WHERE reversal.reversed_transaction_id = OLD.id
     ) THEN
    RETURN NEW;
  END IF;

  RAISE EXCEPTION 'Posted transaction % is immutable; use a linked reversal', OLD.id;
END;
$$;

CREATE OR REPLACE FUNCTION private.reject_ledger_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, private
AS $$
BEGIN
  RAISE EXCEPTION '% rows are append-only', TG_TABLE_NAME;
END;
$$;

CREATE OR REPLACE FUNCTION private.guard_account_opening_balance()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, private
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Financial accounts are archived, not deleted';
  END IF;

  IF (NEW.workspace_id IS DISTINCT FROM OLD.workspace_id
      OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
      OR NEW.opening_balance_minor IS DISTINCT FROM OLD.opening_balance_minor
      OR NEW.opening_at IS DISTINCT FROM OLD.opening_at)
     AND EXISTS (
       SELECT 1 FROM public.account_entries WHERE account_id = OLD.id
     ) THEN
    RAISE EXCEPTION 'Account workspace, currency, and opening balance are immutable after ledger activity';
  END IF;

  RETURN NEW;
END;
$$;

CREATE TRIGGER transactions_apply_reversal
  AFTER INSERT ON public.transactions
  FOR EACH ROW EXECUTE FUNCTION private.apply_transaction_reversal();
CREATE TRIGGER transactions_guard_mutation
  BEFORE UPDATE OR DELETE ON public.transactions
  FOR EACH ROW EXECUTE FUNCTION private.guard_transaction_mutation();
CREATE TRIGGER transaction_splits_reject_mutation
  BEFORE UPDATE OR DELETE ON public.transaction_splits
  FOR EACH ROW EXECUTE FUNCTION private.reject_ledger_mutation();
CREATE TRIGGER account_entries_reject_mutation
  BEFORE UPDATE OR DELETE ON public.account_entries
  FOR EACH ROW EXECUTE FUNCTION private.reject_ledger_mutation();
CREATE TRIGGER financial_accounts_guard_opening_balance
  BEFORE UPDATE OR DELETE ON public.financial_accounts
  FOR EACH ROW EXECUTE FUNCTION private.guard_account_opening_balance();

CREATE CONSTRAINT TRIGGER transactions_integrity_after_change
  AFTER INSERT OR UPDATE ON public.transactions
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION private.assert_transaction_integrity_trigger();
CREATE CONSTRAINT TRIGGER transaction_splits_integrity_after_change
  AFTER INSERT OR UPDATE OR DELETE ON public.transaction_splits
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION private.assert_transaction_integrity_trigger();
CREATE CONSTRAINT TRIGGER account_entries_integrity_after_change
  AFTER INSERT OR UPDATE OR DELETE ON public.account_entries
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION private.assert_transaction_integrity_trigger();

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workspaces ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workspace_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.telegram_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.activity_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.admin_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.financial_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_methods ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transaction_splits ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.account_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bot_updates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bot_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL PRIVILEGES ON TABLE
  public.profiles,
  public.user_settings,
  public.workspaces,
  public.workspace_members,
  public.user_roles,
  public.telegram_accounts,
  public.categories,
  public.notifications,
  public.activity_logs,
  public.admin_logs,
  public.financial_accounts,
  public.payment_methods,
  public.transactions,
  public.transaction_splits,
  public.account_entries,
  public.bot_updates,
  public.bot_events
FROM PUBLIC, anon, authenticated;
