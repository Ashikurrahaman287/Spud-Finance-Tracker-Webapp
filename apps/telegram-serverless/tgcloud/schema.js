import { integer, table, text } from 'sdk/db';

export const telegramPendingRegistrations = table(
  'telegram_pending_registrations',
  {
    telegramUserId: integer('telegram_user_id').primaryKey(),
    email: text('email').notNull(),
    mode: text('mode').notNull().default('register'),
    expiresAt: integer('expires_at').notNull(),
  },
);

export const telegramIdentityLinks = table('telegram_identity_links', {
  telegramUserId: integer('telegram_user_id').primaryKey(),
  supabaseUserId: text('supabase_user_id').notNull(),
  linkedAt: integer('linked_at').notNull(),
});

export const telegramAuthSessions = table('telegram_auth_sessions', {
  telegramUserId: integer('telegram_user_id').primaryKey(),
  supabaseUserId: text('supabase_user_id').notNull(),
  accessToken: text('access_token').notNull(),
  refreshToken: text('refresh_token').notNull(),
  expiresAt: integer('expires_at').notNull(),
  updatedAt: integer('updated_at').notNull(),
});
