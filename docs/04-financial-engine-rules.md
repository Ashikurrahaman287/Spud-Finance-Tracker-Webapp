# Financial Engine Rules

## Numeric and Time Standards

- Store every amount as integer minor units in PostgreSQL `BIGINT`; do not persist IEEE floating-point values for money.
- Store the ISO 4217 currency code on every amount-bearing record. Validate supported currency and exponent rules from a maintained ISO currency reference. Currency minor-unit exponents differ; do not assume two decimals for every currency.
- Parse user-facing decimal strings using a decimal-safe parser, validate the currency's permitted precision, then convert once to integer minor units. Reject excess fractional precision rather than silently rounding.
- Store event timestamps as UTC `timestamptz`. Keep a workspace/user IANA timezone for calendar grouping and display. A user's local day/month boundaries are translated to UTC query bounds; timestamps themselves are not rewritten.
- Use UUIDs for all application IDs. Use database-generated UUIDs or cryptographically secure UUIDs; do not derive identity from usernames.

## Ledger Model and Balance Calculation

`financial_accounts.opening_balance_minor` is the account's signed economic position at `opening_at`. `account_entries.amount_minor` is the signed change in that position. Ledger entries join to `transactions.transaction_date` for economic-time reporting; `account_entries.created_at` is an audit timestamp. For each account and currency:

$$\text{balance}(a,c,t)=\text{openingBalance}(a,c)+\sum_{e:\,e.account=a,\,e.currency=c,\,e.transactionDate\le t} e.\text{amountMinor}$$

Use the signed economic-position convention:

| Account behavior | Ledger delta |
| --- | ---: |
| Asset receives income/refund | Positive |
| Asset pays an expense or sends a transfer | Negative |
| Liability purchase/increased amount owed | Negative (reduces net worth) |
| Liability payment/reduced amount owed | Positive |

This gives liabilities a negative economic balance. The UI can display debt owed as the absolute value of a negative credit-card balance. Inactive/archived accounts remain in historical totals and are excluded from new transaction choices, not from balance history.

The account balance is derived, not independently mutable. Transaction dates must not precede the selected account's opening date. A cached balance projection may be introduced only as a rebuildable optimization with atomic updates and reconciliation against the ledger; it is not the source of truth. Opening-balance changes after activity are posted as adjustment transactions, not direct updates.

## Income, Expenses, Transfers, Cash Flow, Net Worth

- **Income:** Sum income split magnitudes per workspace, period, and currency, applying `+amount` to original transactions (`reversed_transaction_id IS NULL`) and `-amount` to linked reversal transactions. Include original rows with `posted` or `reversed` status so a correction does not erase the original reporting period.
- **Expenses:** Apply the same signed split rule to expense transactions. A reversal transaction must mirror the original's category and split amounts, so reports subtract the correction in its own period without losing history. Card purchases count as expenses when recorded; later card payment is a transfer and must not count as another expense.
- **Transfers:** One user action creates one transfer transaction and linked ledger movements. A same-currency asset-to-asset transfer debits source and credits destination by equal minor units. Transfer movements are excluded from income/expense and net cash flow. A credit-card payment decreases the bank asset and increases the liability's signed balance, without counting expense again.
- **Cash flow:** For the product's income/expense report, `net cash flow = income - expenses` per currency and period. Transfers are excluded. If an account-movement report is offered, label it separately and show transfer movements explicitly.
- **Net worth:** Sum signed economic balances for asset and liability accounts within a workspace, at a point in time, separately by currency. Never add amounts with different currency codes.
- **Currency conversion:** A converted report is a separate view requiring an explicit reporting currency and rate source/date. Store the rate snapshot, source, timestamp, and conversion methodology used. Mark output as converted/estimated; do not rewrite original transaction or ledger currencies. Without conversion inputs, show per-currency subtotals only.

## Transfers and Currency Conversion

The launch default is same-currency transfers. The user chooses source account, destination account, and amount. The database transaction creates the transfer plus the two ledger entries atomically and checks both accounts belong to the same authorized workspace and currencies match.

If cross-currency transfers are enabled, require explicit source amount, destination amount, both currencies, and a recorded rate snapshot. The user must confirm the receiving amount before posting. The conversion rate is informational/auditable and must be applied using integer arithmetic with a specified rounding policy. Any bank/FX fee is a separate expense split in the appropriate currency. Never infer a rate from the account's preferred display currency or silently round a destination amount.

## Splits and Categories

Income and expense transactions may have one or multiple category splits. Split magnitudes are nonnegative integers in the transaction's currency, and the sum must equal the transaction header amount exactly. The API/server-side posting operation validates splits and categories belong to the same workspace. Transfers are not categorized as income or expense in the initial data model.

## Atomicity and Idempotency

A posting operation is one PostgreSQL transaction containing:

1. Idempotency-key lookup/claim scoped to workspace, API source, and operation.
2. Transaction header, split rows, and all ledger entries.
3. Audit/activity metadata that is safe to persist.
4. A stable response/result reference for retries.

A unique constraint is the final duplicate-prevention mechanism; request-level in-memory checks are insufficient. Retries with the same key and same payload return the original result. Reusing the key with a different payload returns a conflict. Telegram `update_id` is unique and tied to the committed result. All ledger movements must be inserted together; database constraints reject partial or cross-workspace references.

## Corrections, Reversals, and Voids

- A posted financial fact is never hard-deleted or edited in place to change amount, currency, account, category, or date.
- Before posting, an invalid draft can be discarded. After posting, correct it with a reversal that creates exact opposite ledger movements and a linked correcting transaction. For income/expense reversals, copy the original category split amounts exactly; the database validates ledger reversal and split mirroring.
- A void operation is represented by status/history plus the appropriate reversal movements; it must never simply hide original ledger rows from balance calculation.
- Original and reversal remain visible in history with links and reason. The original's status becomes `reversed` but remains in its original-period report; the linked reversal negates its category and ledger effect in the correction period. Permissions and audit events record who initiated the correction.
- Duplicate reversal is prevented by unique transaction and ledger relationships. Corrections never silently rewrite historical balances or reports.

## Precision, Limits, and Validation

The initial schema bounds all monetary values to an absolute maximum of `9,000,000,000,000,000` minor units, below PostgreSQL `BIGINT` overflow and JavaScript's exact integer maximum. Reject overflow before commit. Validate supported ISO currency membership/exponent, positive transaction amount, split equality, account/category workspace ownership, permitted account state, opening-date boundary, timestamp range, and transfer rules server-side and with database constraints where feasible. The database enforces uppercase three-letter currency-code shape, not full ISO membership; validate against maintained application reference data. Never silently cast arbitrary `BIGINT` values through JavaScript `number`; use decimal-string transport.

## Reporting Safety

- Every query is restricted to one authorized workspace and a finite time range.
- Group date buckets in the user's/workspace's configured timezone while persisting UTC instants.
- Include currency in grouping keys and result DTOs. Treat missing currency as invalid data.
- Use the transaction/split classifications for income and expense summaries; use the ledger for balances and account movement. These are related views, not interchangeable sums.
- Reconcile account balances to opening balances plus ledger entries, and reconcile income/expense splits to their transaction headers. Schedule reconciliation only in a proper worker/maintenance environment, not as a long Vercel function.
