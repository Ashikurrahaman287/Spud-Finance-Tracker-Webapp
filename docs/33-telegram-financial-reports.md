# Telegram Financial Reports

## Commands and Data Flow

`/today`, `/l7`, and `/l30` call the signed Next.js internal activity route. The route authenticates the bot request and calls the service-only `bot_get_financial_activity` RPC. The RPC resolves the active Telegram association to its Supabase profile and workspace; the client cannot provide a user or workspace ID. Activity rows and exact per-currency summaries are returned in stable pages using one snapshot timestamp.

The bot displays chronological individual activity, oldest first, and puts the financial summary after all activity. Long reports are split into Telegram-sized messages without changing row order. `/month` asks for a calendar month and then offers PDF or Excel (.xlsx) through inline buttons. Both exports include the monthly history and exact per-currency summaries; PDF uses an installed Bengali-capable font for the Taka sign, while Excel contains Overview and Transactions worksheets. Reports are generated in memory and no temporary files or financial data are retained by the bot.

## Date Rules

The workspace timezone determines the report's local date. If it is unset or blank, the RPC uses UTC. Boundaries are half-open local-calendar windows:

- Today: local today at 00:00 inclusive through tomorrow at 00:00 exclusive.
- Last 7 days: local today minus 6 days at 00:00 inclusive through tomorrow at 00:00 exclusive.
- Last 30 days: local today minus 29 days at 00:00 inclusive through tomorrow at 00:00 exclusive.

This includes the current calendar day, handles month/year rollover with date arithmetic, and avoids using the database server timezone for the user's window.

## Accounting and Precision

Only posted `income` and `expense` transactions feed income, expense, net cash flow, counts, category totals, and highest expense. Category amounts use transaction splits; transactions without splits are reported as `Uncategorized`. Percentages are rounded to one decimal place and are zero when the relevant total is zero.

Debt/credit principal, repayments, and collections are reported separately from income and expenses using debt-credit event history. The event's principal transfer row is represented by its logical debt/credit event rather than duplicated. Separately posted interest and fees remain ordinary income/expense rows and affect those totals. Transfers do not affect net cash flow. Income and expense totals use signed account-ledger entries so reversal entries offset the original transaction. Closing balances use the existing signed account balance definition, reported per currency and account without converting currencies.

Aggregates use PostgreSQL `NUMERIC` and are serialized as integer-minor-unit strings so large exact sums are not rounded by JavaScript JSON number parsing. Individual transaction amounts continue to use the existing `amount_minor BIGINT` ledger design. A stable page order and snapshot timestamp prevent gaps or duplicates during a report read. The query is workspace-scoped by the authenticated Telegram association and never accepts a Supabase user/workspace ID from the bot.

## Database Changes

- `20261211000600_bot_financial_reports.sql` adds the date-window helper, report indexes, and aggregate report RPC.
- `20261211000700_financial_report_exact_totals.sql` keeps aggregate amounts numeric and serializes them as exact strings.
- `20261214000100_telegram_financial_activity_reports.sql` adds the service-role-only, paginated activity and monthly report RPC. It has not been applied to production.

The activity API is protected by the existing HMAC-SHA256 timestamp/nonce/body-signature gateway. It retains the RPC's 50,000-record maximum and returns an explicit error instead of silently truncating larger reports.

## Verification Status

SQL regression tests cover timezone and calendar boundaries, workspace isolation, debt/credit events and settlements, transfer exclusion from cash flow, reversals, monthly boundaries, and summary-to-ledger reconciliation. Python tests cover message ordering/splitting, the month/format flow, and valid PDF/XLSX exports.

Applying the new Supabase migration and deploying the web route are required before the updated bot can load activity reports. No production migration, Vercel deployment, Docker image build, or bot restart is performed by this change.
