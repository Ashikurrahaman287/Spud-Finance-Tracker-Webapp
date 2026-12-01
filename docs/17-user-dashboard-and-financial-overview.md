# User Dashboard and Financial Overview

## Implementation Status

The dashboard route and page shell are implemented without fabricated financial data. The page shows the authenticated profile name and real empty states until accounts and transactions exist.

## Dashboard API

`GET /api/v1/dashboard?from=YYYY-MM-DD&to=YYYY-MM-DD` is authenticated and private/no-store. It derives the caller from verified Supabase claims, selects only the caller's active default workspace membership, validates date parameters, and queries RLS-authorized financial accounts and transactions.

The response contains:

- Workspace identity.
- Active account summaries with ledger-derived balances.
- Income totals grouped by currency.
- Expense totals grouped by currency.
- The ten latest authorized transactions.

## Financial Rules

Balances use `opening_balance_minor + SUM(account_entries.amount_minor)` through `get_account_balance`. Income and expense totals include only posted, non-transfer transactions and remain separate per ISO currency. Reversed originals are not independently returned as posted activity. Transfers are excluded from income and expense totals. Liability/net-worth presentation is deferred until account UI and explicit reporting rules are implemented.

## Date and Security Behavior

Optional from/to values must use ISO date shape and cannot be reversed. UTC query bounds are used while the full user timezone-boundary conversion will be completed with reporting UI. No client user or workspace ID determines data ownership. RLS and membership checks remain authoritative.

## Performance

The API queries active accounts and limited recent transactions; ledger balances are read through indexed account/entry relationships and a narrow database RPC. It does not download full histories or perform chart aggregation in the browser. Private responses disable shared caching.

## Verification

Lint, typecheck, and production build pass. The financial integrity suite passes in the disposable local database. Live hosted cross-user testing remains pending a linked development project and test identities.
