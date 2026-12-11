# Telegram Income and Expense Entry

## Status

Implemented against the existing transaction ledger and Telegram pairing flow.

- `/income` and `/expense` use a private-chat FSM for amount, workspace category, optional description, date, and explicit confirmation/cancellation.
- Categories are read from the linked user's active workspace. Default income and expense categories are seeded for existing and newly created workspaces; workspace categories remain extensible.
- The signed internal API resolves the active Telegram pairing to the user's profile and workspace. The bot itself has no Supabase key.
- Confirmed transactions are stored in `transactions`, `transaction_splits`, and `account_entries`; amounts remain exact integer minor units, consistent with the existing schema.
- Calendar dates are converted to midnight in the linked workspace timezone. Drafts expire after 20 minutes and use a stable idempotency key on retry.

## Required Architecture

The flow is Telegram update → aiogram → signed internal API → identity-resolving bot RPC → shared transaction/ledger tables. The bot must never use Supabase service-role credentials or submit user/workspace IDs derived from chat input. The RPC validates the active Telegram association, workspace role, account, category type, amount precision, and idempotency key.

The current internal bot API authenticates the bot service with an HMAC signature and uses a server-only Supabase credential for the restricted RPC. It resolves the linked Telegram identity to the same Supabase profile UUID used by the webapp, but does not forward an end-user Supabase JWT. A per-user JWT exchange remains required if the stricter JWT-only requirement is retained.

## Required Safety Behavior

Every draft expires, remains scoped to the current Telegram chat/user FSM, and requires explicit confirm/cancel. Confirmation uses a stable draft idempotency key. Account and category workspace/type are revalidated before posting. A timeout never produces an unkeyed retry. Draft state is in memory; a bot restart discards drafts without saving them.

## Amount Rules

The bot parses decimal strings with `Decimal`, rejects zero, negative, malformed, and over-precision values, and never uses floating-point arithmetic for money. The RPC enforces the preferred currency's minor-unit precision and ledger range. Dates must be valid ISO calendar dates and are stored using the workspace timezone.

## Verification

The bot test suite covers successful income/expense flows, invalid amount/date/category, cancellation, duplicate confirmation, expired drafts, unauthenticated starts, and backend errors. Local SQL checks cover ledger writes, idempotency, invalid amounts/categories, unlinked identities, workspace isolation, and restricted RPC grants.
