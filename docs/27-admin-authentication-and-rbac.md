# Admin Authentication and RBAC

## Existing Role Model

The migration defines `support`, `admin`, and `super_admin` platform roles in `user_roles`, but ordinary public role assignment remains prohibited. Existing RLS grants allow self role reads and prevent direct role inserts/updates. Audit logs and admin functions are already reserved by grants/policies.

## Missing Implementation

No dedicated admin login route, permission helper, super-admin bootstrap, admin API namespace, or admin layout exists yet. Implementing these now would require a server-controlled bootstrap/revoke policy and audit workflow not specified by existing migrations.

## Privacy Boundary

Admins must not receive routine private financial transactions or balances. Support and admin permissions must be limited to metadata and aggregate operational views. Ordinary users cannot modify role or audit data.

## Verification

The existing RLS suite passes directly. Production admin accounts and role assignments were not changed.
