# System Architecture

## Component Diagram

```mermaid
flowchart LR
  Browser[Browser: user or admin] -->|HTTPS, Supabase Auth session| Web[Next.js App Router]
  Web --> Pages[Web UI and /admin UI]
  Web --> Routes[Next.js Route Handlers]
  Routes -->|user-scoped JWT client| Auth[Supabase Auth]
  Routes -->|Postgres over Supabase client, RLS enforced| DB[(Supabase PostgreSQL)]
  Auth -->|JWT identity| Routes
  Bot[Python aiogram bot on independent VPS] -->|HTTPS long polling to Telegram| Telegram[Telegram Bot API]
  Bot -->|HMAC-signed HTTPS, restricted bot routes| Internal[Next.js internal bot APIs]
  Internal -->|validate Telegram link, map identity, run same operations| Routes
  Internal --> DB
  Admin[Admin dashboard in Next.js] -->|server-verified admin role| Routes
  Routes -->|aggregate-only / audited metadata| DB
  VPS[Docker VPS deployment option] -. hosts .-> Web
  VPS -. hosts independently .-> Bot
```

The Next.js Route Handlers are the application boundary for web and bot writes. The bot does not connect to PostgreSQL, use the Supabase service-role key, or receive arbitrary user IDs as authorization. Both interfaces invoke the same server-side domain operations, and a committed transaction is immediately visible to the other interface through the shared database.

## Request and Data Flows

### Web request

1. The browser obtains and maintains an Auth session through Supabase Auth using the supported SSR cookie flow.
2. A Route Handler verifies the session server-side, validates the payload, and resolves the requested workspace against membership.
3. The server uses a user-scoped Supabase client. PostgreSQL RLS repeats the workspace membership check.
4. A single database transaction records the transaction, splits, ledger movements, and idempotency result.
5. The response is user-specific and sent with `Cache-Control: private, no-store`.

### Telegram request

1. The bot receives updates by long polling over HTTPS from Telegram on its independent VPS.
2. It uses the immutable numeric `from.id`, never a Telegram username, and rejects updates without an authenticated actor.
3. It authenticates to the internal API using a rotated service secret and signed request metadata (method, path, body digest, timestamp, nonce). The API verifies the signature in constant time and rejects stale or replayed requests.
4. The API resolves the Telegram ID to a linked account and authorized workspace; the bot cannot choose a Supabase user UUID.
5. The API invokes the same validation, permission, transaction and idempotency logic as the web API. Ambiguous natural-language drafts require a user confirmation before commit.
6. The bot acknowledges the update only after a stable result is recorded. Duplicate updates return the existing result rather than creating duplicate financial rows.

### Admin request

Admin screens live in the Next.js app but use a separate server-side platform-role check. Routine APIs provide aggregate, non-financial metrics and operational metadata. They do not expose transaction listings or balances across users. Every privileged mutation is separately authorized and written to an append-only admin log.

## Deployment Modes

| Concern | A. Hobby: development and personal testing | B. Commercial production: Pro or VPS |
| --- | --- | --- |
| Permitted use | Personal, non-commercial use only under the current Hobby terms | For Vercel, verify current Pro/service terms permit the proposed commercial use; otherwise deploy the portable Next.js container to a VPS. |
| Web runtime | Small stateless Next.js Route Handlers; short database calls; no persistent local state | Same code and environment contract. Vercel Pro or standard Node.js in Docker. |
| Bot runtime | Not deployed as a Vercel Function. Use local development or an independent VPS. | Long-running aiogram polling process in its own Docker container on an independent VPS. |
| Persistent data | Supabase PostgreSQL only; no local-disk persistence | Supabase PostgreSQL only; no Vercel-specific storage dependency. |
| Scheduled/background work | No frequent schedules or work requiring guaranteed background execution. No Vercel cron dependency in the initial product. | Bot handles polling outside web runtime. Any later batch job must be separately designed and hosted outside request functions unless a suitable portable mechanism is approved. |
| Cache | Private responses not cached; static public assets may use normal CDN caching | Same policy; no user-specific shared cache. |
| Portability | Avoid Vercel-only APIs, edge runtime assumptions, and persistent storage | `output: standalone`/ordinary Node server and documented environment variables support VPS deployment. |

## Verified Vercel Hobby Constraints

Checked against the official pages on **2026-12-01**. Published quotas and terms can change; recheck before each deployment decision.

| Current documented item | Hobby value / condition | Architectural response |
| --- | --- | --- |
| Commercial use | Terms §4 says Hobby Services may only be used for personal or non-commercial use | Do not operate the public commercial SaaS on Hobby. Keep Hobby to personal development/testing. |
| Function maximum duration | 300 seconds maximum; default and max shown as 300 seconds | Keep handlers short; no long jobs, polling, or batch report generation. |
| Function memory/CPU | 2 GB / 1 vCPU default and maximum in the limits comparison | Keep server work bounded and query-driven. |
| Monthly function usage | 1,000,000 invocations; 4 CPU-hours; 360 GB-hours provisioned memory in Hobby usage table | Avoid chatty client polling and redundant API/database calls; monitor usage. |
| Deployments | 100 deployments/day and 100 builds/hour are documented Hobby rate limits | Avoid automated deployment loops; use normal review/deploy cadence. |
| Build duration | 45 minutes per deployment | Keep the monorepo focused and build only required targets. |
| Static source upload | 100 MB | Exclude build output, Python environments, local data, and secrets. |
| Runtime logs | Stored for 1 hour | Send operational telemetry to a provider-neutral application logger if longer retention is later required; never log financial bodies or secrets. |
| Cron jobs | Up to 100 per project in the general limits table; usage/pricing page governs execution limits | No cron is required initially; do not poll at high frequency or rely on cron for financial consistency. |
| Proxied request timeout | 120 seconds for proxied requests | Do not use rewrites as an asynchronous job system. |
| Git organization repositories | Hobby does not support connecting projects to Git repositories owned by GitHub organizations | Use a personal repo for personal testing or select a suitable paid/VPS deployment path. |

This is not a guarantee of application throughput: included usage, rate limits, runtime conditions and plan rules are distinct and may be updated by Vercel.

## Security, Caching, and Performance

- Keep `SUPABASE_SECRET_KEY` and the bot HMAC secret server-side only. The browser receives only the public Supabase URL and publishable key. Legacy `service_role`/`anon` keys are not the preferred names for new projects.
- Authenticated responses containing profiles, workspace details, balances, transactions, reports, exports, or bot data must use `Cache-Control: private, no-store`; do not use static generation, ISR, a shared CDN cache, or unkeyed server data cache for them.
- Cache only immutable public assets or non-sensitive public metadata. A future private cache requires explicit user/workspace keying, authorization before read, short TTL, invalidation tests, and proof that no cache key can cross tenants; default remains no cache.
- Use cursor pagination ordered by `(occurred_at, id)` and index tenant/date access paths. Bound page sizes, report windows, and response sizes.
- Aggregate using database-side queries scoped to one workspace and one currency at a time. Avoid fetching full ledgers into a function.
- Use the Node.js runtime for Route Handlers unless a concrete portable requirement justifies another runtime. Avoid Vercel-specific SDKs in core business logic.
- No transaction is committed based only on natural-language parsing. Parsing creates a draft; user confirmation is a separate authenticated action.

## Failure and Recovery Boundaries

Supabase PostgreSQL is the source of truth. If web or bot runtime restarts, committed transactions remain durable; uncommitted requests can be retried using idempotency keys. Telegram update IDs are recorded before acknowledgment. Database backups, point-in-time recovery availability, retention, and restore drills depend on the selected Supabase plan and must be confirmed before production. Export and account deletion are application workflows that must respect legal retention and audit requirements.

## Official Vercel References

- [Hobby Plan](https://vercel.com/docs/plans/hobby), last updated 2026-11-12; retrieved 2026-12-01.
- [Limits](https://vercel.com/docs/limits), last updated 2026-09-16; retrieved 2026-12-01.
- [Terms of Service](https://vercel.com/legal/terms), last updated 2026-10-19; retrieved 2026-12-01; see §4 (Hobby Plan) and the separate general usage restrictions.

The terms and plan pages are authoritative and may change. Vercel Pro is a paid candidate, not an automatic legal determination for a commercial SaaS. Confirm applicable terms, data processing terms, and current pricing/features with Vercel before launch. A VPS is the portability fallback, but still requires operational security and backup planning.
