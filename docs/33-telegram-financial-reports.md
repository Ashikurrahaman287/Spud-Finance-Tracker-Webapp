# Telegram Financial Reports

## Commands and Data Flow

`/today`, `/l7`, and `/l30` call the existing signed Next.js internal summary route. The route authenticates the bot request and calls the service-only `bot_get_financial_summary` RPC. The RPC resolves the active Telegram pairing to its Supabase profile and workspace; the client cannot provide a workspace ID. Report aggregates are calculated in PostgreSQL and only the compact aggregate response is sent to the bot.

The bot formats the returned per-currency totals, category breakdowns, cash flow, highest expense, current debt/credit balances, and period principal events. Inline buttons switch between Today, 7 days, and 30 days. Empty periods show an explicit no-activity message and zero totals.

## Date Rules

The workspace timezone determines the report's local date. If it is unset or blank, the RPC uses UTC. Boundaries are half-open local-calendar windows:

- Today: local today at 00:00 inclusive through tomorrow at 00:00 exclusive.
- Last 7 days: local today minus 6 days at 00:00 inclusive through tomorrow at 00:00 exclusive.
- Last 30 days: local today minus 29 days at 00:00 inclusive through tomorrow at 00:00 exclusive.

This includes the current calendar day, handles month/year rollover with date arithmetic, and avoids using the database server timezone for the user's window.

## Accounting and Precision

Only posted `income` and `expense` transactions feed income, expense, net cash flow, counts, category totals, and highest expense. Category amounts use transaction splits; transactions without splits are reported as `Uncategorized`. Percentages are rounded to one decimal place and are zero when the relevant total is zero.

Debt/credit balances are current workspace balances. Borrowed/lent principal and repayments/collections are reported separately from income and expenses using debt-credit event history. Only separately posted interest and fees affect income/expense totals. Principal is never added to net cash flow.

Aggregates use PostgreSQL `NUMERIC` and are serialized as integer-minor-unit strings so large exact sums are not rounded by JavaScript JSON number parsing. Individual transaction amounts continue to use the existing `amount_minor BIGINT` ledger design. The query aggregates in Postgres and does not fetch transaction histories into the bot.

## Database Changes

- `20261211000600_bot_financial_reports.sql` adds the date-window helper, report indexes, and aggregate report RPC.
- `20261211000700_financial_report_exact_totals.sql` keeps aggregate amounts numeric and serializes them as exact strings.

Existing report consumers should use the `currencies` array. The earlier totals/recent-transactions response is no longer returned by the bot report RPC.

## Verification Status

Local SQL tests cover timezone and calendar boundaries, empty/income-only/expense-only/mixed periods, category percentages, highest expense, workspace isolation, debt/credit principal exclusion, repayment/collection activity, and a 1,025-row aggregate exceeding `BIGINT`. Python tests cover message formatting, command period selection, navigation, empty output, and exact large-value formatting.

No web dashboard was added. No hosted Supabase project was selected and no production deployment or hosted Auth/RLS verification was performed.
