# Authentication Implementation

**Status checked:** 2026-12-12  
**Scope:** Passwordless email OTP UI and server-verified Supabase Auth sessions. Hosted provider-backed end-to-end testing remains pending; no intended hosted project is confirmed.

## Architecture

- Supabase Auth owns email verification and sessions. The web app uses passwordless email OTP and stores no password or password hash.
- `@supabase/ssr` provides separate browser and request-scoped server clients using the public project URL and publishable key.
- `src/proxy.ts` is the Next.js 16 session-refresh proxy. It calls `auth.getClaims()` and passes refreshed cookies/headers through. It uses `Cache-Control: private, no-store` on protected paths.
- The protected route-group layout independently calls `auth.getClaims()` and redirects unauthenticated requests. Proxy matching is not the authorization boundary; server layouts, Route Handlers, and RLS enforce access themselves.
- Server code verifies identity with `getClaims()` (or `getUser()` when a fresh user record is needed). It does not use `getSession()` alone for authorization.
- Supabase secret/service-role keys are not used in the auth flow. The browser only receives the publishable key.

## Routes Implemented

| Route | Behavior |
| --- | --- |
| `/register` | Calls `signInWithOtp` with `shouldCreateUser: true`, verifies the numeric email code with `verifyOtp({ type: "email" })`, initializes the caller's profile, and continues to workspace onboarding. |
| `/login` | Calls `signInWithOtp` with `shouldCreateUser: false`, verifies the numeric email code, initializes/retrieves the caller's profile, and continues to onboarding or the dashboard. The response is generic and does not accept a redirect target. |
| `/auth/callback` | Exchanges an Auth PKCE code, verifies claims, and initializes the signed-in user's own profile. Callback destinations are allow-listed. |
| `/forgot-password`, `/reset-password` | Legacy URLs redirect to `/login?status=passwordless-only`; password recovery and password updates are not offered. |
| Protected pages | Server-rendered pages independently verify Auth claims; data access is constrained by user sessions and RLS. |

The `auth.users` UUID is the profile ID. The authenticated-only `ensure_authenticated_profile()` RPC creates only the caller's profile; workspace/account setup occurs in the protected onboarding flow after verification. Both email templates used by the UI must deliver codes: **Confirm signup** for registration and **Magic Link** for existing-user login.

## Session and Cookie Handling

- Browser session uses the official SSR browser client and cookie-compatible storage, not a custom localStorage identity scheme.
- Server clients are created per request using `cookies()`; refresh writes from Server Components are tolerated because Next disallows cookie writes during rendering. The Proxy is responsible for normal refresh response cookies.
- Protected routes are forced to request-render with `cookies()`; no private route is statically prerendered when build-time environment variables are absent.
- The Proxy matcher covers the protected route paths and reset route. Each protected server layout still verifies claims, so a matcher omission cannot grant access.
- No open redirect parameter is used. Callback routing is allow-listed in code.
- Default Supabase sessions otherwise remain active until sign-out or another configured termination event; hosted session timebox/inactivity/single-session controls require project-level review, and some controls are plan-dependent.

## Configuration

Copy `apps/web/.env.example` to ignored `apps/web/.env.local` after creating the development project. Set:

- `NEXT_PUBLIC_SUPABASE_URL`: the actual development project URL.
- `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`: its `sb_publishable_...` key. `NEXT_PUBLIC_SUPABASE_ANON_KEY` is accepted only as a legacy public-key fallback.
- `NEXT_PUBLIC_APP_URL`: optional canonical HTTPS origin for email-change redirects; local development can fall back to the current origin.
- `SUPABASE_SECRET_KEY`: server-only key used only by the signed bot API's privileged RPC client. The legacy `SUPABASE_SERVICE_ROLE_KEY` is accepted only as a fallback when this variable is absent. Neither key is used by browser clients or normal session-scoped data access.

The local `supabase/config.toml` enables email signup and confirmation, configures an eight-digit OTP and a 60-second resend interval, and allows `http://localhost:3000/auth/callback`. It configures separate OTP-only templates for signup confirmation and Magic Link login. The hosted project does not inherit local configuration: its Auth provider, both email templates, SMTP, Site URL, and redirect allow-list require manual Dashboard configuration. The production SMTP sender and hosted project are not confirmed.

### OTP email templates

The web form requests both registration and login codes through `signInWithOtp`, but Supabase uses different templates. Registration uses **Confirm signup**; login uses **Magic Link**. Both templates must contain `{{ .Token }}` and must not require a link click because the UI accepts only a numeric code. The repository config sets the local templates, but production Supabase does not read these files automatically. In the intended project's Dashboard, configure both templates with OTP-only content, for example:

```html
<h2>Confirm your email</h2>
<p>Enter this one-time code in Spud Finance Tracker:</p>
<p style="font-size: 28px; font-weight: bold; letter-spacing: 8px;">{{ .Token }}</p>
<p>If you did not request an account, you can ignore this email.</p>
```

Remove `{{ .ConfirmationURL }}`, `{{ .TokenHash }}`, and any sign-in/confirmation link button from **both** templates. Save the templates, then request fresh codes. No Vercel redeploy is needed for email-template-only changes. A wrong Confirm signup template breaks registration; a wrong Magic Link template breaks login even when the Auth API request succeeds.

If OTP verification succeeds but profile setup fails, verify that migration `20261201001100_email_signup_profiles.sql` is applied to that same Supabase project. The email account is already confirmed; do not sign up repeatedly or keep reusing the consumed OTP. After the migration and app code are deployed, the user can sign in with the same email and request a new OTP to retry profile initialization before continuing to onboarding.

## Security Notes

- Login and sign-up display generic messages and do not disclose account existence or identity details. Password reset routes are disabled redirects.
- `ensure_authenticated_profile()` is an authenticated-only, security-definer RPC that requires the caller's verified Supabase email and inserts only that caller's profile. It cannot accept another user's ID. Callback uses metadata only for the user who owns the verified session and preserves an existing name when metadata is absent.
- Client user IDs, form IDs, URL IDs, and editable JWT metadata are not used as identity.
- Database RLS remains authoritative for profile and workspace data. Public sign-up creates only the authenticated user's own profile; workspace initialization remains behind the existing onboarding RPC.
- Telegram linking remains an optional signed-in workflow using immutable Telegram numeric IDs; Telegram usernames are not authentication factors.

## Verification and Known Limitations

Verified locally on 2026-12-12:

- `pnpm lint`, `pnpm typecheck`, and `pnpm build` pass with `@supabase/ssr` installed.
- Registration code delivery, OTP verification, profile creation, onboarding, workspace creation, and dashboard access succeeded against local Supabase with synthetic test data and Mailpit.
- Logout returned to login; a direct dashboard request after logout redirected to login.
- Supabase publishable-key configuration fails closed when required values are missing. No `.env.local` was created; local runtime values were process-scoped.
- A local existing-user login request was reproduced: Supabase sent the default Magic Link email while the UI expected a numeric code. The local Magic Link template is now configured to send `{{ .Token }}` and has a regression test; its live retest is blocked because the local PostgREST image could not be pulled after restarting Supabase.

Not verified against hosted Auth:

- The updated Magic Link template against a restarted local stack, hosted registration/login, hosted SMTP delivery, provider rate limits, hosted redirect settings, and production session policies.
- Cross-user isolation through hosted Auth sessions; only the local transactional RLS suite was run.

Before enabling public registration, configure hosted email signup/confirmation, OTP-only Confirm signup and Magic Link templates, production SMTP, the Auth Site URL, and the exact callback allow-list. Apply reviewed migrations to the intended project and test registration, login, profile, onboarding, logout, and session refresh against staging. Do not copy production credentials into local development.
