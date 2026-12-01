# Web Application Layout and Design System

## Visual Direction

The protected application uses a restrained fintech interface: navy primary surfaces, blue interaction accents, white cards, neutral borders, and limited success/warning/error status colors. It avoids decorative gradients, large marketing sections, and fabricated financial data.

Primary tokens are documented in CSS:

- Page: `#F5F7FA`
- Surface: `#FFFFFF`
- Primary navy: `#0A2342`
- Secondary navy: `#163B63`
- Accent: `#3478C9`
- Text: `#182230`
- Muted text: `#667085`
- Border: `#E4E7EC`
- Success: `#16A36A`
- Warning: `#E9A23B`
- Error: `#DC5555`

## Application Shell

`AppShell` provides desktop sidebar navigation, header, profile/avatar fallback, logout action, and a five-item mobile bottom navigation. Protected layout verification remains server-side through Supabase claims and does not trust browser state.

Navigation includes Dashboard, Accounts, Transactions, Reports, and Settings. Placeholder modules do not fabricate financial records or balances.

## Components

Reusable primitives include primary/secondary/outline/ghost/destructive buttons, cards, empty states, status badges, and selects. Forms use semantic labels, visible focus states, loading states, and bounded text fields.

## Responsive Behavior

The desktop sidebar is fixed at widths above 760px. Narrow screens replace it with a bottom navigation, preserve usable header height, and constrain content width to prevent horizontal overflow. The layout is intended to verify at 320, 375, 430, tablet, 1366, and 1920px widths.

## Authentication Integration

The shell reads the profile display name from the server and falls back to a safe generic name. Logout continues to use the existing Supabase SSR sign-out button. Telegram-only account creation and RLS remain unchanged.

## Verification

Verified in this environment:

- ESLint passes.
- TypeScript passes.
- Production build passes.
- Protected route layout compiles.
- Reports, dashboard, accounts, transactions, onboarding, and settings routes compile.

Hosted responsive browser and multi-device screenshot testing require a running browser session or dev server with suitable test tooling.
