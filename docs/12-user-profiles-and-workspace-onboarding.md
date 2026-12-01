# User Profiles and Workspace Onboarding

## Profile and Preference Architecture

The Supabase Auth UUID remains the permanent identity. `profiles.id` references `auth.users.id`; users may update only `full_name` and may not update identity or platform role fields. `user_settings` stores `preferred_currency`, IANA `timezone`, `date_format`, and `language` for the same Auth identity.

New users verify an email during website registration; the verified user's profile is created through self-scoped RLS. They initialize a personal workspace through the protected onboarding flow. Telegram pairing is optional and happens afterward.

## Onboarding Lifecycle

The profile has `pending`, `in_progress`, and `completed` onboarding states plus an optional completion timestamp.

- `/onboarding` is protected and derives identity from the verified Supabase session.
- `initialize_default_workspace` is a trusted, user-scoped RPC that creates at most one active personal workspace and owner membership for the caller.
- Repeated initialization finds the caller's existing active membership instead of creating another workspace.
- `complete_onboarding` validates name, workspace name, ISO-shaped currency, IANA timezone, and language values, then persists profile, settings, and workspace changes atomically.

The RPCs do not accept a user ID or owner ID. They derive `auth.uid()` internally and require the existing active owner membership before completion.

## Currency and Time

Initial currency choices are BDT, USD, EUR, GBP, INR, AED, SGD, MYR, JPY, CAD, and AUD. The default is BDT. Changing preference does not modify transactions or account balances. Supported IANA timezone choices include Asia/Dhaka and UTC. Timestamps remain UTC in PostgreSQL and are converted for display.

## Settings

`/settings` lets the authenticated user update their name and preferences. It reads workspace metadata for display but does not expose direct workspace creation or ownership controls.

## Security and Verification

Profile, settings, and workspace reads remain governed by Task 05 RLS policies. Workspace creation and completion use `SECURITY DEFINER` RPCs with fixed search paths, `auth.uid()` derivation, and authenticated-only execution grants. No service-role key is used in the web app.

## Known Limitations

- Onboarding does not yet redirect users automatically from every dashboard entry point.
- Workspace/member selection is limited to a single private default workspace.
- The timezone list is intentionally bounded to common initial choices rather than presenting a full IANA list.
- Live hosted-account testing requires a linked Supabase development project and Telegram-provisioned test identity.
