import { apiError, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);
  const supabase = await createSupabaseServerClient();
  const { data: membership } = await supabase.from("workspace_members").select("workspace_id").eq("user_id", userId).eq("status", "active").limit(1).maybeSingle();
  if (!membership) return success(request, []);

  const includeArchived = new URL(request.url).searchParams.get("include_archived") === "true";
  let query = supabase.from("payment_methods").select("id,label,method_type,account_id,is_active").eq("workspace_id", membership.workspace_id).order("label", { ascending: true });
  if (!includeArchived) query = query.eq("is_active", true);
  const { data, error } = await query;
  if (error) return apiError(request, "INTERNAL_ERROR", "Payment methods could not be retrieved", 500);
  return success(request, data ?? []);
}
