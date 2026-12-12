import { db, fetch, kv } from 'sdk';
import { eq } from 'sdk/db';

import { createRegistrationService } from './registration-service.js';
import { createBackendApi } from './backend-api.js';
import { resolveTelegramSession } from './session.js';
import { createSupabaseAuth } from './supabase-auth.js';
import {
  hasSupabasePublicConfig,
  hasBackendConfig,
  BACKEND_API_BASE_URL,
  SUPABASE_PUBLISHABLE_KEY,
  SUPABASE_URL,
} from './public-config.js';
import {
  telegramIdentityLinks,
  telegramAuthSessions,
  telegramPendingRegistrations,
} from '../schema.js';

export function createAuthRuntime() {
  if (!hasSupabasePublicConfig() || !hasBackendConfig()) return null;

  const auth = createSupabaseAuth({
    url: SUPABASE_URL,
    publishableKey: SUPABASE_PUBLISHABLE_KEY,
    fetcher: fetch,
  });

  const pendingStore = {
    async get(telegramUserId) {
      return db
        .select()
        .from(telegramPendingRegistrations)
        .where(eq(telegramPendingRegistrations.telegramUserId, telegramUserId))
        .get();
    },
    async save(telegramUserId, pending) {
      await db
        .insert(telegramPendingRegistrations)
        .values({ telegramUserId, ...pending })
        .onConflictDoUpdate({
          target: telegramPendingRegistrations.telegramUserId,
          set: { email: pending.email, expiresAt: pending.expiresAt },
        })
        .run();
    },
    async delete(telegramUserId) {
      await db
        .delete(telegramPendingRegistrations)
        .where(eq(telegramPendingRegistrations.telegramUserId, telegramUserId))
        .run();
    },
  };

  const identityStore = {
    async get(telegramUserId) {
      return db
        .select()
        .from(telegramIdentityLinks)
        .where(eq(telegramIdentityLinks.telegramUserId, telegramUserId))
        .get();
    },
    async link(telegramUserId, supabaseUserId) {
      await db.run(
        'INSERT INTO telegram_identity_links (telegram_user_id, supabase_user_id, linked_at) ' +
          'VALUES (:telegram_user_id, :supabase_user_id, :linked_at) ' +
          'ON CONFLICT (telegram_user_id) DO NOTHING',
        {
          ':telegram_user_id': telegramUserId,
          ':supabase_user_id': supabaseUserId,
          ':linked_at': Math.floor(Date.now() / 1000),
        },
      );
      const current = await this.get(telegramUserId);
      return current?.supabaseUserId === supabaseUserId;
    },
  };

  const backendApi = createBackendApi({
    baseUrl: BACKEND_API_BASE_URL,
    publishableKey: SUPABASE_PUBLISHABLE_KEY,
    fetcher: fetch,
    resolveSession,
  });

  const sessionStore = {
    get(telegramUserId) {
      return db
        .select()
        .from(telegramAuthSessions)
        .where(eq(telegramAuthSessions.telegramUserId, telegramUserId))
        .get();
    },
    async save(telegramUserId, session) {
      await db
        .insert(telegramAuthSessions)
        .values(session)
        .onConflictDoUpdate({
          target: telegramAuthSessions.telegramUserId,
          set: {
            supabaseUserId: session.supabaseUserId,
            accessToken: session.accessToken,
            refreshToken: session.refreshToken,
            expiresAt: session.expiresAt,
            updatedAt: session.updatedAt,
          },
        })
        .run();
    },
    async delete(telegramUserId) {
      await db
        .delete(telegramAuthSessions)
        .where(eq(telegramAuthSessions.telegramUserId, telegramUserId))
        .run();
    },
  };

  const registration = createRegistrationService({
    auth,
    pendingStore,
    identityStore,
    sessionStore,
    linkIdentity: async (_telegramUserId, accessToken, initData) => {
      try {
        await backendApi.linkTelegramIdentity(accessToken, initData);
        return { ok: true };
      } catch (error) {
        return {
          ok: false,
          error: { kind: error?.kind === 'conflict' ? 'conflict' : 'backend' },
        };
      }
    },
    resolveSession: (telegramUserId) => resolveSession(telegramUserId),
    allowAttempt: async (key, limit, ttl) =>
      (await kv.incr(`auth:${key}`, 1, { ttl })) <= limit,
    acquireRegistration: (telegramUserId, _email, ttl) =>
      kv.add(`auth:registration-lock:${telegramUserId}`, 1, { ttl }),
    releaseRegistration: (telegramUserId) =>
      kv.delete(`auth:registration-lock:${telegramUserId}`),
  });

  async function resolveSession(telegramUserId) {
    const stored = await sessionStore.get(telegramUserId);
    const nowSeconds = Math.floor(Date.now() / 1000);
    if (!stored) return { authenticated: false };

    const needsRefresh = stored.expiresAt <= nowSeconds + 60;
    const lockKey = `auth:refresh-lock:${telegramUserId}`;
    if (needsRefresh && !(await kv.add(lockKey, 1, { ttl: 30 }))) {
      return { authenticated: false, reason: 'refresh_in_progress' };
    }
    try {
      return await resolveTelegramSession({
        telegramUserId,
        readSession: (id) => sessionStore.get(id),
        writeSession: (id, value) => sessionStore.save(id, value),
        deleteSession: (id) => sessionStore.delete(id),
        refreshSession: (refreshToken) => auth.refreshSession(refreshToken),
        nowSeconds,
      });
    } finally {
      if (needsRefresh) await kv.delete(lockKey);
    }
  }

  return { identityStore, registration, resolveSession, sessionStore };
}

export function telegramUserIdFromContext(context) {
  const id = context?.initData?.user?.id;
  return Number.isSafeInteger(id) && id > 0 ? id : null;
}
