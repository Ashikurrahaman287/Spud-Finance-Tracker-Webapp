# Database Blueprint

**No SQL migrations are part of this document.** Names and types below are a logical blueprint; exact PostgreSQL DDL, enums, policies, and constraints will be reviewed and implemented through Supabase CLI migrations in later roadmap tasks.

## Conventions and Tenant Boundary

- PostgreSQL is the source of truth. All primary IDs are UUIDs; timestamps are `timestamptz` stored and exchanged in UTC.
- Monetary amounts and movements use signed integer minor units in `BIGINT`, never floating-point. Each monetary row carries an uppercase ISO 4217 currency code (`CHAR(3)` or validated text).
- Every tenant-owned financial object includes `workspace_id`. Access is granted through an active `workspace_members` row for `auth.uid()`; ownership is not inferred from client-supplied user IDs.
- Referential integrity should include workspace-aware composite foreign keys where practical, so a row cannot reference an account/category belonging to another workspace.
- Posted financial facts are append-only. Correct through reversal/void records, not destructive updates or deletes.
- `created_at`/`updated_at` are audit metadata, not client-controlled fields. The transaction's `transaction_date` is the economic event time and is stored as UTC `timestamptz`.

## Entity Map

```mermaid
erDiagram
  AUTH_USERS ||--|| PROFILES : identifies
  PROFILES ||--|| USER_SETTINGS : configures
  PROFILES ||--o{ WORKSPACE_MEMBERS : joins
  WORKSPACES ||--o{ WORKSPACE_MEMBERS : contains
  PROFILES ||--o{ TELEGRAM_ACCOUNTS : links
  WORKSPACES ||--o{ FINANCIAL_ACCOUNTS : owns
  WORKSPACES ||--o{ CATEGORIES : defines
  WORKSPACES ||--o{ PAYMENT_METHODS : defines
  WORKSPACES ||--o{ TRANSACTIONS : records
  TRANSACTIONS ||--o{ TRANSACTION_SPLITS : classifies
  TRANSACTIONS ||--o{ ACCOUNT_ENTRIES : moves
  FINANCIAL_ACCOUNTS ||--o{ ACCOUNT_ENTRIES : receives
  CATEGORIES ||--o{ TRANSACTION_SPLITS : classifies
  PAYMENT_METHODS ||--o{ TRANSACTIONS : labels
  TELEGRAM_ACCOUNTS ||--o{ BOT_UPDATES : receives
  BOT_UPDATES ||--o{ BOT_EVENTS : produces
  PROFILES ||--o{ ACTIVITY_LOGS : acts
  PROFILES ||--o{ ADMIN_LOGS : administers
  PROFILES ||--o{ USER_ROLES : may_have
```

Supabase Auth owns credentials and `auth.users.id`; application profile rows reference that UUID with a deletion policy designed for the account-erasure workflow. `user_roles` contains platform roles and is separate from workspace roles.

## Core Entities

| Entity | Important fields and relationships | Ownership / rules |
| --- | --- | --- |
| `profiles` | `id` (Auth user UUID, PK/FK); `full_name`; `avatar_url`; `status`; timestamps | One profile per Auth identity. No credentials. Auth deletion must wait until memberships and retained financial ownership are resolved. |
| `user_settings` | `id`; unique `user_id` FK; `preferred_currency`; IANA `timezone`; `date_format`; `language`; timestamps | Private to that user. Currency shape is constrained in SQL; supported ISO code membership is validated by application reference data. |
| `workspaces` | `id`; `name`; `workspace_type`; `created_by`; `timezone`; optional `reporting_currency`; `archived_at`; timestamps | No default workspace is created by these migrations. Onboarding will create it and its owner membership together. |
| `workspace_members` | `id`; `workspace_id`; `user_id`; role (`owner`, `editor`, `viewer`); status; `joined_at`; `created_by`; timestamps | Unique `(workspace_id,user_id)` and at most one active owner. A later controlled onboarding operation must create a workspace with its owner. |
| `user_roles` | `id`; `user_id`; role (`admin`, `support`); `granted_by`; required reason; `created_at`; optional `revoked_at` | Platform-wide and distinct from workspace roles. RLS is enabled, privileges revoked, and there is no user-facing grant path. |
| `telegram_accounts` | `id`; `user_id`; immutable numeric `telegram_user_id` (`BIGINT`, unique); optional mutable `telegram_username`; `first_name`; `linked_at`; status; timestamps | Numeric ID is identity. A Telegram ID remains unique after unlinking; no token or message text is stored. |
| `financial_accounts` | `id`; `workspace_id`; `name`; `account_type`; `account_class`; ISO-shaped `currency_code`; `opening_balance_minor` (`BIGINT`); `opening_at`; `is_active`; `description`; timestamps | Workspace-scoped and composite-keyed for tenant/currency-safe references. Liabilities have negative economic balances. Opening fields become immutable after ledger activity; archive instead of delete. |
| `transactions` | `id`; `workspace_id`; `created_by`; `transaction_type`; positive `amount_minor` (`BIGINT`); `currency_code`; `transaction_date`; description/notes; `status`; `idempotency_key`; source; optional external ref/payment method; optional `reversed_transaction_id` and reason; timestamps | Unique `(workspace_id,source,idempotency_key)` and external reference. The reversal row points to the original; insertion marks the original `reversed`. Transfers are not income/expense. |
| `transaction_splits` | `id`; `transaction_id`; `workspace_id`; `category_id`; positive `amount_minor` (`BIGINT`); optional description; `split_order`; `created_at` | Income/expense only. Deferred validation requires split total to equal transaction amount when splits exist and category type must match. |
| `categories` | `id`; `workspace_id`; optional same-workspace `parent_id`; `name`; `category_type`; `icon`; `color`; `is_system`; `is_active`; timestamps | Active `(workspace_id,category_type,lower(name))` is unique. Category IDs used by splits cannot be deleted. |
| `payment_methods` | `id`; `workspace_id`; optional same-workspace account; `label`; `method_type`; `is_active`; timestamps | No payment credentials. Transaction references use a workspace-aware foreign key. |
| `account_entries` | `id`; `workspace_id`; `account_id`; `transaction_id`; `entry_type`; signed `amount_minor` (`BIGINT`); `currency_code`; `created_at`; optional `reversal_of_entry_id` | Immutable ledger rows. Composite foreign keys require matching workspace and currency on transaction and account. Same-currency transfers are deferred-validated as equal/opposite. |
| `notifications` | `id`; `user_id`; optional `workspace_id`; type; minimal JSON payload; `read_at`; `dismissed_at`; `created_at` | User/workspace scoped. Payload contains no redundant transaction detail or credentials. |
| `activity_logs` | `id`; optional actor/workspace; action; entity type/UUID; source; request ID; redacted JSON metadata; `created_at` | Operational/security metadata only. Excludes request bodies, secrets, descriptions, and message content. |
| `admin_logs` | `id`; optional `admin_user_id`; action; target type/UUID; required reason; request ID; redacted metadata; `created_at` | No routine transaction access. User-table grants are revoked and no admin policies are created. |
| `bot_updates` | `id`; unique `telegram_update_id` (`BIGINT`); optional Telegram user/workspace; update type; processing status; result transaction; attempts; safe error code; timestamps | Unique update ID deduplicates retries. No raw message body or token. |
| `bot_events` | `id`; optional `bot_update_id`/Telegram ID; event type/status; correlation ID; redacted metadata; `created_at` | Operational trace, not a financial ledger. Avoid raw text and sensitive amounts. |

## Relationships and Constraints

- A user may belong to multiple workspaces; each workspace has one or more members and one owner. Onboarding creates a personal workspace and active `owner` membership in the same transaction.
- Workspace-owned foreign keys should ensure account, category, payment method, transaction, and split workspace IDs agree.
- `transactions` and `account_entries` have workspace-aware references and unique idempotency/transaction-account constraints to prevent duplicate application.
- Posted income/expense totals are validated in the database transaction: all split magnitudes are positive and sum exactly to header amount. Splits and corresponding ledger entries commit together.
- The implemented initial transfer rule is exactly two economically opposite movements of the same transaction currency. Composite account/transaction currency foreign keys reject cross-currency transfers. Add them only in a reviewed future migration with explicit source/target amount, rate snapshot, rounding rule, and user confirmation.
- Reversals link to the original transaction and reverse each original ledger movement exactly once. A unique constraint prevents duplicate reversal of the same original entry.
- Check constraints reject non-ISO-shaped currency text, nonpositive transaction amounts where applicable, invalid kind/status combinations, and malformed timestamp/range fields. Validate actual ISO membership in application/schema reference data, not a length check alone.

## Indexing and Query Shape

Create indexes from observed query paths and verify with `EXPLAIN (ANALYZE, BUFFERS)` in a safe test database. Initial candidates:

- `workspace_members(user_id, status, workspace_id)` for membership checks.
- `transactions(workspace_id, transaction_date DESC, id DESC)` for cursor history and reports.
- `account_entries(workspace_id, account_id, created_at, id)` for account movement scans. Historical balance queries join each entry to its transaction's `transaction_date`.
- `transaction_splits(workspace_id, category_id, transaction_id)` for category reports.
- Unique indexes for transaction idempotency, Telegram update ID, active Telegram numeric ID, and membership keys.
- Index all foreign keys used by joins and RLS predicates; avoid redundant indexes that slow every write.

Use keyset pagination with a stable `(occurred_at,id)` cursor, maximum page size, explicit period bounds, and a workspace filter. Do not return unlimited history or aggregate multiple currencies in one sum.

## Migration Set

| Migration | Responsibility |
| --- | --- |
| `20261201000100_identity_workspaces_and_audit.sql` | Profiles, settings, workspaces/memberships, platform roles, Telegram identity, categories, notifications, and redacted activity/admin logs. |
| `20261201000200_financial_accounts_transactions_and_ledger.sql` | Accounts, payment methods, transactions, splits, append-only `account_entries`, and bot update/event tracking. |
| `20261201000300_financial_integrity_and_rls.sql` | Deferred ledger/split/reversal checks, append-only guards, RLS enabled on all 17 tables, and no policies or user-facing grants. |

The SQL suite in `supabase/tests/financial_integrity.sql` uses synthetic rows inside a transaction and rolls them back. It passed against disposable PostgreSQL 17.12. It does not create Supabase Auth users, and the migrations have not been applied to a Supabase project.

## Implemented RLS Baseline and Ownership

RLS is enabled on all 17 application tables in the initial migrations, with **no policies and no table grants to `PUBLIC`, `anon`, or `authenticated`**. This is deliberately deny-by-default preparation, not a usable user API. Task 05 must add and test least-privilege policies and explicit grants. Intended ownership: `profiles`/`user_settings` are self-scoped; workspace and financial records are membership-scoped; `user_roles`, `admin_logs`, and bot operational tables require controlled server/admin access. No RLS bypass for routine admin browsing is designed.

Supabase secret keys (legacy `service_role`) bypass RLS and are not used for normal web or bot business operations. Internal bot APIs use a user-scoped authorization decision and narrow database functions rather than broad secret-key queries.

## Future Subscription Data (Not Initial Schema)

If billing is approved later, add isolated tables such as `plans`, `subscriptions`, `subscription_events`, and `entitlements`, with provider IDs, status history, effective dates, and idempotent webhook events. Do not add these tables or integrate a billing provider in the initial scope. Subscription state must not be used as a substitute for workspace membership or financial-data authorization.
