# Income and Expense Transaction Management

## Posting Boundary

Income and expense writes use `POST /api/v1/transactions` and require an `Idempotency-Key`. The Route Handler derives the caller from a verified Supabase session and validates workspace/account/category shape before calling `post_income_expense`.

The database RPC:

- Derives the authenticated creator.
- Verifies owner/editor workspace membership.
- Verifies the active account, workspace, and currency.
- Validates category type and workspace.
- Inserts the transaction and split atomically.
- Inserts exactly one matching positive/negative account entry.
- Records the source as web.

## Amount and Currency

Amounts are positive BIGINT integer minor units. Income creates a positive ledger movement; expense creates a negative movement. No JavaScript floating-point arithmetic is used for posting. Account and transaction currency must match.

## Idempotency and Pagination

The existing transaction uniqueness key is `(workspace_id, source, idempotency_key)`. A repeated key for the same operation must not create another transaction. The transaction list API uses bounded cursor pagination with a stable transaction date/id cursor and a maximum 100-item page.

## Transaction Status and Corrections

Posted transactions remain append-only. Corrections use the existing reversal RPC, which keeps the original record and creates opposite ledger movements. Posted records cannot be edited or deleted through ordinary table privileges.

## UI and Security

The `/transactions` page uses the shared shell and empty states. Cross-workspace accounts/categories and archived-account posting are rejected in the database operation. Direct ledger table writes remain denied to authenticated application users.

## Verification

Lint, typecheck, and production build pass. The financial integrity and RLS suites pass in disposable PostgreSQL. Live browser posting and hosted account/category test data remain pending project credentials.
