# Authentication Implementation

**Status checked:** 2026-12-01  
**Scope:** Passwordless email OTP UI and server-verified Supabase Auth sessions. Hosted provider-backed end-to-end testing remains pending; no intended hosted project is confirmed.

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
| `/register` | Supabase passwordless email OTP sign-up. Email confirmation uses a one-time email code verified with `verifyOtp`; the verified user profile is created through self-scoped RLS, then the user proceeds to workspace onboarding. |
| `/login` | Supabase passwordless email OTP sign-in with generic verification errors and a fixed redirect to `/dashboard`. No request-controlled redirect target is accepted. |
| `/auth/callback` | Exchanges the PKCE code, verifies claims, retrieves the user, idempotently upserts the user's own profile through RLS, and allows only `/dashboard`, `/onboarding`, or `/reset-password` as a destination. Error details and codes are not rendered or logged. |
| `/forgot-password` | Requests a Supabase email recovery link with an internal callback target and generic account-existence-safe confirmation. |
| `/reset-password` | Request-rendered route; requires a verified session before showing the password update form. Successful reset signs out and returns to login. |
| `/dashboard`, `/accounts`, `/transactions`, `/settings` | Protected placeholder pages only; no finance data/features. |

Password validation requires at least 12 characters with lowercase, uppercase, digit, and symbol. The Supabase Confirm signup email template must render `{{ .Token }}` so users receive the OTP accepted by the registration screen. Email recovery links require the Auth redirect allow-list to include the callback URL. The `auth.users` UUID is the profile ID; profile creation is application-managed because no database trigger exists. Workspace/account setup happens in the protected onboarding flow after verification.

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
- `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`: its `sb_publishable_...` key. `NEXT_PUBLIC_SUPABASE_ANON_KEY` is accepted only as a legacy public-key fallback.
- `NEXT_PUBLIC_APP_URL`: optional canonical HTTPS origin for email-change redirects; local development can fall back to the current origin.
- `SUPABASE_SECRET_KEY`: server-only key used only by the signed bot API's privileged RPC client. The legacy `SUPABASE_SERVICE_ROLE_KEY` is accepted only as a fallback when this variable is absent. Neither key is used by browser clients or normal session-scoped data access.

The local `supabase/config.toml` enables email sign-ups and confirmation, configures a 12-character mixed-complexity password policy, a six-digit OTP, and a 60-second resend interval, and allows `http://localhost:3000/auth/callback`. The hosted project needs equivalent Auth provider, confirmation, OTP email template, password, SMTP, and redirect settings configured manually in its Dashboard. The project is not currently linked. Configure a production-grade SMTP sender before public release; no vendor or paid service has been selected.

### Fixing a signup email that contains a sign-in link

The registration page calls `signUp()` and then verifies the emailed code with `verifyOtp({ type: "signup" })`. Production Supabase does not read the repository's local HTML template automatically. In the intended Supabase project's Dashboard, open **Authentication → Email Templates → Confirm signup** and replace the body with an OTP-only message, for example:

```html
<h2>Confirm your email</h2>
<p>Enter this one-time code in Spud Finance Tracker:</p>
<p style="font-size: 28px; font-weight: bold; letter-spacing: 8px;">{{ .Token }}</p>
<p>If you did not request an account, you can ignore this email.</p>
```

Remove `{{ .ConfirmationURL }}`, `{{ .TokenHash }}`, and any sign-in/confirmation link button from this **Confirm signup** template. Save the template, then submit a fresh sign-up or resend its confirmation code. No Vercel redeploy is needed for an email-template-only change. The confirmation link template is separate from the **Magic Link** template; changing Magic Link alone does not fix signup confirmation emails.

If OTP verification succeeds but profile setup fails, verify that migration `20261201001100_email_signup_profiles.sql` is applied to that same Supabase project. The email account is already confirmed; do not sign up repeatedly or keep reusing the consumed OTP. After the migration and app code are deployed, the user can sign in with the same email and request a new OTP to retry profile initialization before continuing to onboarding.

## Security Notes

- Login, sign-up, reset, and callback display generic messages and do not disclose account existence or identity details.
- `ensure_authenticated_profile()` is an authenticated-only, security-definer RPC that requires the caller's verified Supabase email and inserts only that caller's profile. It cannot accept another user's ID. Callback uses metadata only for the user who owns the verified session and preserves an existing name when metadata is absent.
- Password recovery tokens are handled by Supabase Auth and are not written to app tables or logs.
- Client user IDs, form IDs, URL IDs, and editable JWT metadata are not used as identity.
- Database RLS remains authoritative for profile and workspace data. Public sign-up creates only the authenticated user's own profile; workspace initialization remains behind the existing onboarding RPC.
- Telegram linking remains an optional signed-in workflow using immutable Telegram numeric IDs; Telegram usernames are not authentication factors.

## Verification and Known Limitations

Verified locally:

- `pnpm lint`, `pnpm typecheck`, and `pnpm build` pass with `@supabase/ssr` installed.
- The public registration route renders, while protected routes remain server-verified and dynamic.
- Server/client configuration fails closed when project URL/key are missing; no `.env.local` or real credentials are present.
- With no Supabase environment variables, `/register`, `/login`, `/forgot-password`, and `/reset-password` return HTTP 200, and an unauthenticated `/dashboard` request redirects to `/login`.
- Browser-side validation rejects malformed email, weak passwords, mismatched confirmation, and malformed OTP before Supabase requests.

Not verified against hosted Auth:

- Registration, email delivery, email confirmation, login/session persistence, recovery email delivery, and password reset against Supabase Auth.
- Provider rate limits, email templates, and actual redirect allow-list behavior.
- Cross-user isolation is covered by the Task 05 SQL RLS tests, not by live hosted Auth sessions.

Before enabling registration for public users, configure hosted email sign-up/confirmation, a `{{ .Token }}` Confirm signup template, production SMTP, password policy, and exact callback allow-list. Apply reviewed migrations to the intended project and test the full email OTP, profile, onboarding, sign-in, and recovery flow. Do not copy production credentials into local development.
