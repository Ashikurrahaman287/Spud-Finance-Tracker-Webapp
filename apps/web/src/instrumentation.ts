import { getSupabasePublicConfig, validatePublicAppUrl } from "./lib/supabase/config";

export function register() {
  if (process.env.NEXT_PHASE === "phase-production-build") return;
  getSupabasePublicConfig();
  validatePublicAppUrl();
}