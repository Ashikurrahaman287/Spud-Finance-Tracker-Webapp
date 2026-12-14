import 'server-only';

import { createHash, createHmac, timingSafeEqual } from 'node:crypto';
import type { SupabaseClient } from '@supabase/supabase-js';
import { apiError } from '@/lib/api/response';
import { createSupabaseAdminClient } from '@/lib/supabase/admin';

const MAX_CLOCK_SKEW_SECONDS = 300;
const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[];

type BotApiDatabase = {
  public: {
    Tables: {
      telegram_pairing_tokens: {
        Row: {
          user_id: string;
          token_hash: string;
          expires_at: string;
          consumed_at: string | null;
        };
        Insert: {
          user_id: string;
          token_hash: string;
          expires_at: string;
          consumed_at?: string | null;
        };
        Update: {
          user_id?: string;
          token_hash?: string;
          expires_at?: string;
          consumed_at?: string | null;
        };
        Relationships: [];
      };
      telegram_accounts: {
        Row: {
          user_id: string;
          telegram_user_id: number;
          status: string;
        };
        Insert: {
          user_id: string;
          telegram_user_id: number;
          status: string;
        };
        Update: {
          user_id?: string;
          telegram_user_id?: number;
          status?: string;
        };
        Relationships: [];
      };
    };
    Views: { _empty: never };
    Functions: {
      consume_bot_request_nonce: {
        Args: { p_nonce: string; p_timestamp: string };
        Returns: boolean;
      };
      consume_telegram_pairing: {
        Args: {
          p_token_hash: string;
          p_telegram_user_id: number;
          p_telegram_username?: string | null;
          p_first_name?: string | null;
          p_last_name?: string | null;
        };
        Returns: string;
      };
      lookup_telegram_auth_user: {
        Args: { p_telegram_user_id: number };
        Returns: string | null;
      };
      bot_post_income_expense: {
        Args: {
          p_telegram_user_id: number;
          p_transaction_type: string;
          p_amount: number | string;
          p_category_name: string;
          p_description: string;
          p_transaction_date: string;
          p_idempotency_key: string;
        };
        Returns: Json;
      };
      bot_get_transaction_categories: {
        Args: { p_telegram_user_id: number; p_transaction_type: string };
        Returns: Json;
      };
      bot_create_debt_credit: {
        Args: {
          p_telegram_user_id: number;
          p_record_type: string;
          p_person_name: string;
          p_amount: number | string;
          p_description: string;
          p_opened_on: string;
          p_due_on: string | null;
          p_idempotency_key: string;
        };
        Returns: Json;
      };
      bot_settle_debt_credit: {
        Args: {
          p_telegram_user_id: number;
          p_obligation_id: string;
          p_principal_amount: number | string;
          p_interest_amount: number | string;
          p_fees_amount: number | string;
          p_event_date: string;
          p_idempotency_key: string;
        };
        Returns: Json;
      };
      bot_get_debt_credit: {
        Args: {
          p_telegram_user_id: number;
          p_record_type: string;
          p_obligation_id?: string | null;
          p_include_history?: boolean;
        };
        Returns: Json;
      };
      bot_list_debt_credit_history: {
        Args: { p_telegram_user_id: number; p_record_type: string };
        Returns: Json;
      };
      bot_get_financial_summary: {
        Args: { p_telegram_user_id: number; p_period: string };
        Returns: Json;
      };
      bot_get_financial_activity: {
        Args: {
          p_telegram_user_id: number;
          p_period: string;
          p_month_start: string | null;
          p_offset: number;
          p_limit: number;
          p_snapshot_at: string | null;
        };
        Returns: Json;
      };
    };
    Enums: { _empty: never };
    CompositeTypes: { _empty: never };
  };
};

type BotSupabaseClient = SupabaseClient<BotApiDatabase, 'public'>;

export async function authenticateBotRequest(
  request: Request,
): Promise<{ body: unknown; supabase: BotSupabaseClient } | Response> {
  const contentLength = Number(request.headers.get('content-length') ?? 0);
  if (Number.isFinite(contentLength) && contentLength > 16_384) {
    return apiError(request, 'VALIDATION_ERROR', 'Request is too large', 413);
  }

  const timestamp = request.headers.get('x-bot-timestamp') ?? '';
  const nonce = request.headers.get('x-bot-nonce') ?? '';
  const signature = request.headers.get('x-bot-signature') ?? '';
  const timestampSeconds = Number(timestamp);
  const nowSeconds = Math.floor(Date.now() / 1000);

  if (
    !/^\d{10}$/.test(timestamp) ||
    !Number.isSafeInteger(timestampSeconds) ||
    Math.abs(nowSeconds - timestampSeconds) > MAX_CLOCK_SKEW_SECONDS ||
    !UUID_PATTERN.test(nonce) ||
    !/^[0-9a-f]{64}$/i.test(signature)
  ) {
    return apiError(
      request,
      'UNAUTHENTICATED',
      'Bot authentication failed',
      401,
    );
  }

  const bodyBytes = Buffer.from(await request.arrayBuffer());
  if (bodyBytes.byteLength > 16_384) {
    return apiError(request, 'VALIDATION_ERROR', 'Request is too large', 413);
  }
  const bodyHash = createHash('sha256').update(bodyBytes).digest('hex');
  const url = new URL(request.url);
  const pathAndQuery = `${url.pathname}${url.search}`;
  const canonical = `${timestamp}\n${nonce}\n${request.method.toUpperCase()}\n${pathAndQuery}\n${bodyHash}`;
  const sharedSecret = process.env.BOT_INTERNAL_API_SECRET;
  if (!sharedSecret || sharedSecret.length < 32) {
    return apiError(
      request,
      'INTERNAL_ERROR',
      'Bot service is not configured',
      500,
    );
  }

  const expected = createHmac('sha256', sharedSecret)
    .update(canonical)
    .digest();
  const received = Buffer.from(signature, 'hex');
  if (
    received.length !== expected.length ||
    !timingSafeEqual(received, expected)
  ) {
    return apiError(
      request,
      'UNAUTHENTICATED',
      'Bot authentication failed',
      401,
    );
  }

  let supabase: BotSupabaseClient;
  try {
    supabase = createSupabaseAdminClient<BotApiDatabase>();
  } catch {
    return apiError(
      request,
      'INTERNAL_ERROR',
      'Bot service is not configured',
      500,
    );
  }
  const { data: accepted, error } = await supabase.rpc(
    'consume_bot_request_nonce',
    {
      p_nonce: nonce,
      p_timestamp: new Date(timestampSeconds * 1000).toISOString(),
    },
  );
  if (error)
    return apiError(
      request,
      'INTERNAL_ERROR',
      'Bot request could not be verified',
      500,
    );
  if (accepted !== true)
    return apiError(
      request,
      'UNAUTHENTICATED',
      'Bot request expired or was already used',
      401,
    );

  let body: unknown;
  try {
    body = JSON.parse(bodyBytes.toString('utf8'));
  } catch {
    return apiError(
      request,
      'VALIDATION_ERROR',
      'The submitted information is invalid',
      400,
    );
  }

  return { body, supabase };
}

export function isBotAuthError(
  value: { body: unknown; supabase: BotSupabaseClient } | Response,
): value is Response {
  return value instanceof Response;
}

export function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}
