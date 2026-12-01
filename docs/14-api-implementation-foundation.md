# API Implementation Foundation

## Response and Request Conventions

Versioned application routes live under `/api/v1`. Responses use a success/error envelope with a request ID. Private responses set `Cache-Control: private, no-store`, and the public health route reveals only service and status metadata.

Implemented foundations:

- `GET /api/v1/health`
- `GET /api/v1/me`
- `GET/PATCH /api/v1/profile`
- `GET/PATCH /api/v1/settings`

Financial account and transaction routes are intentionally not implemented in this task.

## Shared Contracts

`@finance-tracker/contracts` contains common success/error envelopes, API metadata, pagination, profile, and settings types. Python consumes equivalent versioned HTTP/JSON contracts as documentation or generated JSON Schema/OpenAPI; it does not import TypeScript source.

## Authentication and Authorization

Normal routes derive identity from `auth.getClaims()` in a request-scoped Supabase server client. Request bodies cannot supply `user_id`, and RLS remains the database authorization boundary. Profile/settings mutations update only the caller's own row.

The internal bot namespace is not exposed because Task08 bot signing and VPS behavior remains future infrastructure. No public provisioning endpoint or service-role browser client exists.

## Validation and Error Handling

Route Handlers reject malformed JSON, unexpected object shapes, invalid full names, unsupported currencies, invalid date formats, and unsupported languages. Database and SQL details are not returned to callers. Internal failures use generic 500 messages and request IDs.

## Remaining API Work

Transaction, transfer, account, category, report, export, internal bot, and admin endpoint groups will be implemented in later tasks using database RPCs and RLS. Pagination defaults and cursor schemas will be finalized with those routes.
