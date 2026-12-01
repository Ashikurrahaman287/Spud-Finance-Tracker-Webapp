import { apiError, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase
    .from("telegram_accounts")
    .select("telegram_user_id,telegram_username,first_name,last_name,linked_at")
    .eq("user_id", userId)
    .eq("status", "active")
    .order("linked_at", { ascending: false })
    .limit(1)
    .maybeSingle();

  if (error) return apiError(request, "INTERNAL_ERROR", "Telegram link status could not be retrieved", 500);
  return success(request, { linked: Boolean(data), account: data });
}
