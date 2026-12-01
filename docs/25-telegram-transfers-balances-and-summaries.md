# Telegram Transfers, Balances, and Summaries

## Status

Blocked by the incomplete internal bot signing/API and Telegram identity-to-workspace resolution from Tasks18/19. No bot transfer, balance, summary, history, or natural-language implementation was added.

## Required Reuse

All operations must call the existing internal backend and controlled financial RPCs. The bot must never calculate balances from chat state or access Supabase directly. Transfers use `post_transfer`; reversals use `reverse_transaction`; balances use ledger-derived account RPCs.

## Required Behavior

Future implementation requires explicit confirmation, same-currency account validation, stable idempotency keys, Telegram update deduplication, timezone-aware summaries, paginated history, and English/Bangla responses. Cross-currency transfers remain rejected without an approved conversion design.

## Security

No arbitrary Telegram-supplied account/workspace/user ID is trusted. All Telegram identity and workspace resolution occurs in the trusted backend. Private summaries remain scoped to the resolved workspace.
