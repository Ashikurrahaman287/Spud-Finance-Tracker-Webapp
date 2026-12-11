CREATE OR REPLACE FUNCTION private.guard_debt_credit_cash_account()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, private
AS $$
DECLARE
  v_active_account_count integer;
BEGIN
  IF NEW.outstanding_minor IS DISTINCT FROM OLD.outstanding_minor THEN
    SELECT count(*) INTO v_active_account_count
    FROM public.financial_accounts AS a
    WHERE a.workspace_id = NEW.workspace_id
      AND a.currency_code = NEW.currency_code
      AND a.is_active;

    IF v_active_account_count <> 1 OR NOT EXISTS (
      SELECT 1 FROM public.financial_accounts AS a
      WHERE a.id = NEW.cash_account_id
        AND a.workspace_id = NEW.workspace_id
        AND a.currency_code = NEW.currency_code
        AND a.is_active
    ) THEN
      RAISE EXCEPTION 'Exactly one active account in the preferred currency is required to settle this record'
        USING ERRCODE = 'P0002';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER debt_credit_records_require_active_cash_account
  BEFORE UPDATE OF outstanding_minor ON public.debt_credit_records
  FOR EACH ROW EXECUTE FUNCTION private.guard_debt_credit_cash_account();

CREATE OR REPLACE FUNCTION private.prevent_debt_credit_account_activation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog, public, private
AS $$
BEGIN
  IF NEW.is_active AND NOT OLD.is_active AND EXISTS (
    SELECT 1 FROM public.debt_credit_records AS r
    WHERE r.counterparty_account_id = OLD.id
      AND r.workspace_id = OLD.workspace_id
  ) THEN
    RAISE EXCEPTION 'Debt and credit counterparty accounts are system-managed and cannot be activated'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER financial_accounts_prevent_obligation_account_activation
  BEFORE UPDATE OF is_active ON public.financial_accounts
  FOR EACH ROW EXECUTE FUNCTION private.prevent_debt_credit_account_activation();

REVOKE ALL ON FUNCTION private.guard_debt_credit_cash_account() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.prevent_debt_credit_account_activation() FROM PUBLIC, anon, authenticated;