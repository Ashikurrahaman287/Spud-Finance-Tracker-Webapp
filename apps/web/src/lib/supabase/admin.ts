import "server-only";

import { createClient } from "@supabase/supabase-js";
import { getSupabasePublicConfig } from "./config";

function getSupabaseAdminKey(): string {
  const secretKey = process.env.SUPABASE_SECRET_KEY?.trim();
  const legacyServiceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY?.trim();
  const key = [secretKey, legacyServiceRoleKey].find(
    (value) => value && !value.startsWith("SERVER_ONLY_PLACEHOLDER") && !value.startsWith("REPLACE_"),
  );

  if (!key) {
    throw new Error(
      "Supabase admin operations require SUPABASE_SECRET_KEY (or legacy SUPABASE_SERVICE_ROLE_KEY).",
    );
  }
  return key;
}

export function createSupabaseAdminClient<Database>() {
  const { url } = getSupabasePublicConfig();
  return createClient<Database>(url, getSupabaseAdminKey(), {
    auth: { autoRefreshToken: false, persistSession: false },
  });
}