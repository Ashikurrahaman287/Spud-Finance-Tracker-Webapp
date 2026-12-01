# Categories, Payment Methods, and Reports

## Categories and Payment Methods

Categories remain workspace-scoped and support income/expense types. Historical transaction splits retain category associations. The category API returns active categories by default and optional archived categories; writes remain governed by existing RLS policies and should use controlled RPC/UI operations rather than public unrestricted inserts.

Payment methods remain separate from financial accounts. The API returns workspace-active methods by default and optional archived methods. Transaction relationships remain workspace-aware and methods carry no credentials or financial authority.

## Report Overview

`GET /api/v1/reports/overview` derives the caller's active workspace and validates optional ISO date bounds. It includes only posted income and expense transactions and excludes transfers. Results are grouped separately by currency. Income, expense, and net cash flow arrays never combine currencies.

## Accuracy and Time

Reversals are represented through reversed transaction relationships and ledger movements. Opening balances are excluded from income/expense totals. Draft and voided states are excluded. Database-side aggregation is preferred and no chart library or browser-side transaction download is introduced.

## Export Limitation

CSV export is not implemented because a safe serverless export still requires bounded report filtering, formula-injection protection, and an explicit result-size policy. This is documented rather than introducing a background worker or paid infrastructure.

## Verification

Lint, typecheck, and production build pass. Category, payment-method, and report routes compile. Live category CRUD and real report aggregation remain pending linked development data and hosted test identities.
