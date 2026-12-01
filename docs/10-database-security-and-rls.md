# Database Security and RLS

**Migration:** `supabase/migrations/20261201000400_rls_grants_and_authorized_operations.sql`  
**Test:** `supabase/tests/rls_security.sql`  
**Status checked:** 2026-12-01. The migration and tests were applied only to a fresh, disposable PostgreSQL 17 test container. No Supabase project is linked; no hosted database was modified.

## Security Inspection Summary

Task 04 created 17 tables in the Data API-exposed `public` schema, enabled RLS, revoked table privileges from `PUBLIC`, `anon`, and `authenticated`, and intentionally created no policies. This was deny-by-default but not usable through authenticated requests. The existing private trigger functions use fixed search paths, but PostgreSQL grants new functions `EXECUTE` to `PUBLIC` by default; the security migration revokes execution on trigger/helper functions and grants only the two safe membership/admin predicates to `authenticated`.

The security migration adds 27 policies, explicit grants, workspace/admin predicates, controlled workspace and transaction RPCs, and immutable audit log triggers. It does not create an auth profile trigger, user-role grant function, service-role key, Telegram link flow, or admin UI.

The Supabase config exposes `public` and `graphql_public` through the Data API. `private` is not an exposed API schema. Exposure is limited by both PostgreSQL grants and RLS, not by hiding the public URL or publishable key.

## Workspace Authorization

The authenticated identity is always `auth.uid()`. There is no `p_user_id` or client-asserted creator input in financial write RPCs. `private.has_workspace_role(workspace_id, roles)` is a `SECURITY DEFINER` predicate that:

- Reads the actor from `auth.uid()` itself.
- Requires an active `workspace_members` row and an allowed role.
- Uses a fixed `search_path`, fully qualified relations, and `row_security = off` to avoid recursive membership-policy evaluation.
- Returns only a boolean; it does not return membership or financial data.
- Is executable by authenticated users only because policies need to call it. `private` is not in the Data API schema list.

Workspace insert is not granted directly. `public.create_workspace` validates the signed-in actor and creates the workspace plus its active owner membership atomically. Membership invitation, acceptance, role change, removal, and ownership transfer are dedicated security-definer operations. Invitations can assign only `editor` or `viewer`; an owner cannot change their own role or remove themselves; ownership transfer requires another active member and updates both roles in one transaction.

## Table Permission Matrix

| Tables | Authenticated read | Direct authenticated write | Policy boundary |
| --- | --- | --- | --- |
| `profiles` | Own profile | Insert own UUID; update `full_name`/`avatar_url` only | `id = auth.uid()` for read/insert/update; no grant for `status` or identity changes |
| `user_settings` | Own row | Insert/update preference columns only | `user_id = auth.uid()`; cannot transfer row ownership |
| `workspaces` | Active members | Owner updates selected settings; no direct insert | Membership required; workspace creation goes through RPC |
| `workspace_members` | Own invitation/membership or same workspace membership | No direct insert/update/delete | Membership mutations use owner-checked RPCs |
| `user_roles` | Own role row; platform admins may inspect roles | No direct mutation | Admin role is not editable through profile or public table writes |
| `telegram_accounts` | Own linked account | No direct insert/update/delete | Linking is reserved for a future verified server workflow |
| `financial_accounts` | Active workspace members | Owner/editor insert; limited metadata/archive update | Membership role checked on every row; workspace/currency/opening columns are not updatable by client |
| `categories` | Active workspace members | Owner/editor insert and limited name/icon/color/archive update | Workspace role checked; category type/system flag/workspace ID cannot be updated |
| `payment_methods` | Active workspace members | Owner/editor insert and limited metadata update | Workspace role checked; account FK includes workspace |
| `transactions` | Active workspace members | No direct insert/update/delete | Posting and reversals use RPCs; transaction creator is derived from `auth.uid()` |
| `transaction_splits` | Active workspace members | No direct insert/update/delete | Created only inside the controlled transaction RPC |
| `account_entries` | Active workspace members | **No direct insert/update/delete** | Ledger writes are only through atomic posting/reversal RPCs; immutable guards remain enabled |
| `notifications` | Own notifications | Update read/dismiss timestamps only | `user_id = auth.uid()` |
| `activity_logs` | Own actor rows | No direct insert/update/delete | Append-only; entries are written by trusted database operations |
| `admin_logs` | Admin/super-admin only | No direct insert/update/delete | Appended by an admin-checked audit RPC; append-only trigger |
| `bot_updates`, `bot_events` | No browser role access | No browser role writes | Server/bot operational data only; no policies or authenticated grants |

`support` is a platform role, not a workspace role. It receives no cross-workspace or transaction access. `admin` and `super_admin` can read admin logs, but platform status alone does not grant access to users' workspaces, balances, or transactions.

## Financial Write Operations

| RPC | Authorization and effect |
| --- | --- |
| `public.post_income_expense` | Requires an active owner/editor membership; validates account/workspace/currency, categories, bounded splits and amount; derives creator from `auth.uid()`; inserts transaction, splits, ledger entry, and activity event in one database transaction. |
| `public.post_transfer` | Requires an active owner/editor membership; both accounts must be active in the same workspace and currency; creates exactly two opposite ledger entries atomically. |
| `public.reverse_transaction` | Requires workspace editor rights; locks a posted transaction, creates a linked reversal, mirrors category splits, writes exact opposite ledger entries, and records the reason. Original remains in history and is marked reversed. |

Authenticated users have `SELECT` on financial tables but no direct transaction/split/ledger DML grants. A security-definer write function is not a general RLS bypass: each function checks workspace membership and validates every referenced row before writing. There is no cross-currency transfer RPC.

## Roles and Admin Boundaries

`user_roles` now permits `support`, `admin`, and `super_admin`; ordinary users have no platform-role row. Public roles cannot insert, update, or delete role records. `private.is_platform_admin()` is based on an active database role row and `auth.uid()`, not JWT user-editable metadata. Support is excluded from that predicate.

`public.record_admin_action` verifies admin/super-admin status and appends a bounded, reason-coded metadata row. `admin_logs` is visible only to platform admins. Routine admin roles do not receive workspace membership and cannot read individual financial tables. Initial super-admin bootstrap is an operator-only task for the actual development/production environment; no bootstrap credential or privileged client route is included here.

## Function and Grant Hardening

- All security-definer functions in the migration pin `search_path`, schema-qualify application/auth relations, and set `row_security = off` where the function must evaluate policy state as its owner.
- Membership predicates are granted to `authenticated` for policy evaluation; trigger functions and other private helpers have `EXECUTE` revoked from `PUBLIC`, `anon`, and `authenticated`.
- Public RPCs revoke execution from `PUBLIC` and `anon`, then grant it only to `authenticated`.
- Table privileges are explicitly granted by table and column. Sensitive profile/status/system fields, workspace IDs during update, financial currencies/opening balances after insert, platform roles, bot tables, and ledger DML are not granted to normal users.
- The service/secret key maps to the privileged `service_role` and bypasses RLS. It is not configured in the app, must remain server-only, and must not be used for ordinary user requests. The bot uses internal authenticated APIs, not a Supabase key.
- Audit rows are protected from `UPDATE` and `DELETE` by triggers as well as missing client grants.

## Test Results

`supabase/tests/rls_security.sql` uses synthetic Auth UUIDs and rolls all fixture rows back. It passed against disposable PostgreSQL 17 with a minimal `auth.uid()` test shim:

- User A read their own workspace, account, transaction, and ledger row; updated permitted profile data; created an authorized transfer and expense through RPCs; and created a workspace with an owner membership through the controlled RPC.
- User B could not read or update User A's workspace/account/transaction/ledger, join the workspace, accept a nonexistent invite, or post a transfer there.
- User A could not directly insert memberships or ledger entries, change their own role, or invite another user as owner.
- An ordinary admin could append/read an admin audit record but could not read a transaction outside their workspace. Support could not read admin logs or transactions.
- `anon` could not select financial data or call workspace creation. Sensitive table/column grants were checked directly.
- Both allowed and denied outcomes were asserted. Fixtures were rolled back; the disposable database container was removed.

This test uses PostgreSQL roles and an `auth.uid()` shim, not a hosted Supabase Auth service. Repeat the suite against a local Supabase stack when the machine has adequate Docker resources and against the actual development project only after manual creation/linking and inspection.

## Remaining Limitations and Risks

- No hosted Supabase project/ref/region is configured, so actual project grants/default privileges, Auth behavior, existing data, and migration history remain unverified. Do not link or push until the Dashboard project is confirmed as development and inspected.
- RLS tests use a disposable PostgreSQL shim; hosted Data API and JWT integration tests are pending a development project.
- Full ISO 4217 membership/exponent validation remains an application responsibility; database checks enforce uppercase three-character shape.
- Profile creation has no trigger by design. Task 06 must upsert the authenticated profile using `auth.uid()` and Task 07 must call `create_workspace` after profile setup.
- Cross-currency transfers are rejected pending explicit exchange-rate, rounding, and confirmation design.
- Do not expose financial routes until the application uses the approved Supabase SSR session flow and handles RPC errors/idempotency safely.
