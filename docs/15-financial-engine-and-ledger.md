# Financial Engine and Ledger

## Accounting Model

Financial rows use UUID identities, UTC `timestamptz`, uppercase ISO currency codes, and positive `BIGINT` transaction amounts. Account movements use signed `BIGINT` minor-unit amounts: positive enters an account and negative leaves an account.

A transaction represents an income, expense, or transfer event. `account_entries` is append-only and authoritative for balances. Opening balance plus posted ledger movements is the balance formula:

`balance = opening_balance_minor + SUM(account_entries.amount_minor)`

## Posting Operations

Controlled database RPCs implement posting:

- `post_income_expense` creates an income or expense, category splits, and one matching ledger movement atomically.
- `post_transfer` creates exactly two opposite same-currency movements for source and destination accounts atomically.
- `reverse_transaction` creates a linked reversal transaction and opposite ledger movements atomically.

The functions derive `auth.uid()` and workspace role. Normal users cannot insert, update, or delete ledger entries through table privileges.

## Integrity and Status

Deferred constraints and triggers validate split totals, category type, entry signs, transfer balance, reversal relationships, account opening dates, and append-only mutations. Posted transactions affect balances only in the ledger. Corrections use reversal plus a new transaction rather than editing or deleting posted history.

Idempotency is unique by `(workspace_id, source, idempotency_key)`. Telegram update identifiers are unique in `bot_updates`.

## Currency Precision

Minor-unit precision depends on ISO currency rules. The initial implementation uses integer values and no floating-point calculations. BDT and USD use 100 minor units per major unit; JPY uses 1. Cross-currency transfers are rejected because source and destination entries are required to use the same currency. Supporting conversion requires explicit source/destination amounts, exchange-rate precision, rounding, and user confirmation in a future migration.

## Balance and Reconciliation

`get_account_balance(account_id)` returns opening balance plus current ledger movements for an authorized account. `reconcile_workspace(workspace_id)` reports missing entries, unbalanced transfers, currency mismatches, and duplicate transaction/account entries. Reconciliation is diagnostic and never rewrites history.

## API and Security

Database RPCs are the service boundary for financial writes. Route Handlers derive session identity and call only authenticated or future internal-service operations. RLS and table privileges prevent direct ledger writes. Cross-workspace account references and cross-currency ledger values are rejected by composite constraints and controlled functions.
