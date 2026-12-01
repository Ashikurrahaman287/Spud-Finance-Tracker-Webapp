# Authentication Implementation

**Status checked:** 2026-12-01  
**Scope:** Email/password UI and server-verified Supabase Auth sessions. No hosted project is configured, so provider-backed end-to-end testing remains pending.

## Architecture

- Supabase Auth owns passwords, credential verification, sessions, confirmation links, and recovery tokens. The app stores no password or password hash.
- `@supabase/ssr` provides separate browser and request-scoped server clients using the public project URL and publishable key.
- `src/proxy.ts` is the Next.js 16 session-refresh proxy. It calls `auth.getClaims()` and passes refreshed cookies/headers through. It uses `Cache-Control: private, no-store` on protected paths.
- The protected route-group layout independently calls `auth.getClaims()` and redirects unauthenticated requests. Proxy matching is not the authorization boundary; server layouts, Route Handlers, and RLS enforce access themselves.
- Server code verifies identity with `getClaims()` (or `getUser()` when a fresh user record is needed). It does not use `getSession()` alone for authorization.
- Supabase secret/service-role keys are not used in the auth flow. The browser only receives the publishable key.

## Routes Implemented

| Route | Behavior |
| --- | --- |
| `/register` | Full name, email, password/confirmation, password visibility, client validation, email/password signup, and generic verification instructions. If signup returns a session, it idempotently creates the caller's profile. |
| `/login` | Email/password sign-in with generic credential/verification errors, a verification resend action, and a fixed redirect to `/dashboard`. No request-controlled redirect target is accepted. |
| `/auth/callback` | Exchanges the PKCE code, verifies claims, retrieves the user, idempotently upserts the user's own profile through RLS, and permits only `/dashboard` or `/reset-password` as a destination. Error details and codes are not rendered or logged. |
| `/forgot-password` | Requests an email recovery link with an internal callback target and generic account-existence-safe confirmation. |
| `/reset-password` | Request-rendered route; requires a verified session before showing the password update form. Successful reset signs out and returns to login. |
| `/dashboard`, `/accounts`, `/transactions`, `/settings` | Protected placeholder pages only; no finance data/features. |

Password validation requires at least 12 characters with lowercase, uppercase, digit, and symbol. Email verification and recovery links require the Auth redirect allow-list to include the local callback URL. The `auth.users` UUID is the profile ID; profile creation is application-managed because no database trigger exists. A default workspace is not created here.

## Session and Cookie Handling

- Browser session uses the official SSR browser client and cookie-compatible storage, not a custom localStorage identity scheme.
- Server clients are created per request using `cookies()`; refresh writes from Server Components are tolerated because Next disallows cookie writes during rendering. The Proxy is responsible for normal refresh response cookies.
- Protected routes are forced to request-render with `cookies()`; no private route is statically prerendered when build-time environment variables are absent.
- The Proxy matcher covers the protected route paths and reset route. Each protected server layout still verifies claims, so a matcher omission cannot grant access.
- No open redirect parameter is used. Callback routing is allow-listed in code.
- After a recovery password update, the current client calls Supabase `signOut()`. Supabase documents password changes as a session-terminating security event, but other-device/session behavior has not been verified against this unconfigured project. Default Supabase sessions otherwise remain active until sign-out or another configured termination event; hosted session timebox/inactivity/single-session controls require project-level review, and some controls are plan-dependent.

## Configuration

Copy `apps/web/.env.example` to ignored `apps/web/.env.local` after creating the development project. Set:

- `NEXT_PUBLIC_SUPABASE_URL`: the actual development project URL.
- `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`: its `sb_publishable_...` key.
- `APP_URL`: canonical local/deployed app URL for operational documentation; browser redirect construction uses the current same-origin and Supabase's allow-list.
- `SUPABASE_SECRET_KEY`: placeholder only; not read by this implementation. If a reviewed future server operation needs it, keep it server-only and never name it `NEXT_PUBLIC_*`.

The local `supabase/config.toml` enables email confirmation, configures a 12-character mixed-complexity password policy and 60-second resend interval, and allows `http://localhost:3000/auth/callback`. The hosted project needs equivalent Auth provider, confirmation, password, and redirect settings configured manually in its Dashboard. The project is not currently linked. Configure a production-grade SMTP sender before public release; no vendor or paid service has been selected.

## Security Notes

- Registration, login, reset, and callback display generic messages; they do not disclose whether a supplied email exists.
- Profile upsert is scoped by `id = auth.uid()` RLS and only writes allowed personal fields. Callback uses metadata only for the user who owns the verified session and preserves an existing name when metadata is absent.
- Password recovery tokens are handled by Supabase Auth and are not written to app tables or logs.
- Client user IDs, form IDs, URL IDs, and editable JWT metadata are not used as identity.
- Database RLS remains authoritative for workspace data. This task does not introduce service-role bypasses or workspace creation after registration.
- Telegram linking remains a future signed-in workflow using immutable Telegram numeric IDs; username/password login is not added.

## Verification and Known Limitations

Verified locally:

- `pnpm lint`, `pnpm typecheck`, and `pnpm build` pass with `@supabase/ssr` installed.
- Protected and recovery routes compile as dynamic/server-rendered routes; public registration remains static UI until submission.
- Server/client configuration fails closed when project URL/key are missing; no `.env.local` or real credentials are present.
- With no Supabase environment variables, `/register`, `/login`, `/forgot-password`, and `/reset-password` return HTTP 200, and an unauthenticated `/dashboard` request redirects to `/login`.
- Browser smoke checks with synthetic input reject malformed email, weak passwords, and mismatched confirmation before any Supabase request.

Not verified due to missing hosted project and credentials:

- Registration, email delivery, email confirmation, login/session persistence, recovery email delivery, and password reset against Supabase Auth.
- Provider rate limits, email templates, and actual redirect allow-list behavior.
- Cross-user isolation is covered by the Task 05 SQL RLS tests, not by live hosted Auth sessions.

Before enabling registration for users, create/link the development project, set the two public local variables, apply reviewed migrations to that intended development project, configure email confirmation and callback URLs, and exercise the real email flow. Do not copy production credentials into local development.
