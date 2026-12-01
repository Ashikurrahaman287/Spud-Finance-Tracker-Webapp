# Financial Account Management

## Supported Accounts

The database supports cash, bank, mobile_wallet, savings, credit_card, liability, and other_asset account types. Asset types use `account_class = asset`; credit card and liability use `account_class = liability`.

## Creation and Opening Balances

`create_financial_account` is authenticated and workspace-editor/owner-only. It validates name, account type, account class, ISO-shaped currency, bounded opening balance, description length, and duplicate active names. The opening balance remains stored in `financial_accounts.opening_balance_minor`; it is not a separate posted transaction and is not editable through ordinary direct table grants.

The authoritative balance remains:

`opening_balance_minor + SUM(account_entries.amount_minor)`

## API and UI

The `/accounts` route lists active and archived accounts with balances and provides account creation. `GET /api/v1/accounts` returns active accounts by default and optional archived records; `POST /api/v1/accounts` creates an account through the controlled RPC. `PATCH /api/v1/accounts` archives or restores an account through the controlled RPC. Account pages and APIs never accept an owner identity as authorization.

## Editing and Archiving

Ordinary account edits are limited to name, is_active, and description by existing RLS grants. Opening balance and currency are not ordinary update columns. `set_financial_account_active` is an owner/editor-controlled RPC for archive and restore. Archived accounts remain in ledger history and are hidden from active account lists.

Telegram income and expense commands use the user's preferred currency. Until the bot supports choosing an account, exactly one active account in that currency is required. The Accounts page reports the current count and allows extra accounts to be archived without deleting ledger history.

## Security and Precision

Workspace/editor authorization is enforced by the RPC and RLS. Cross-workspace access is denied. Monetary values are BIGINT integer minor units and no JavaScript float calculation is used for authoritative balances. Currency totals are not combined across currencies.

## Verification

The account migration applies in the disposable local database. Lint, typecheck, and production build pass. Live account creation and cross-user testing remain pending hosted development credentials and test users.
