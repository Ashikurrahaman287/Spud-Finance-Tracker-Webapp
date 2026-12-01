# Transfers, Transaction History, and Search

## Transfers

`POST /api/v1/transfers` is authenticated, private/no-store, and requires an `Idempotency-Key`. It validates distinct account IDs, positive integer minor units, and transfer dates, then calls `post_transfer`.

The existing RPC:

- Requires owner/editor workspace membership.
- Requires both active accounts in the same workspace and currency.
- Rejects same-account transfers.
- Creates one transfer transaction and equal/opposite source/destination entries atomically.
- Returns only after all ledger writes commit.

Cross-currency transfers are unsupported and rejected. No automatic exchange rate or external currency API is introduced.

## History, Search, and Filtering

`GET /api/v1/transactions` remains workspace-scoped and supports bounded cursor pagination. Server-validated parameters include transaction type, status, date range, search text, sorting, and page limit.

Supported sorts are newest, oldest, highest, and lowest. Arbitrary column names are rejected. Search is parameterized and applied only to the authorized workspace transaction description field. The full result is never returned to the browser.

## Reversals and Dashboard

`reverse_transaction` remains the correction mechanism for posted transfers and transactions. It reverses both ledger movements for transfers while preserving the original records. Reversed totals and balances reconcile through the append-only ledger.

## Verification

Lint, typecheck, production build, and financial integrity SQL tests pass. Hosted cross-user, cross-currency, and live browser test data remain pending a linked development project.
