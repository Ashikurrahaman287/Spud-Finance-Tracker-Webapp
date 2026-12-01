import { apiError, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase
    .from("profiles")
    .select("id,full_name,status")
    .eq("id", userId)
    .maybeSingle();

  if (error) return apiError(request, "INTERNAL_ERROR", "Profile could not be retrieved", 500);
  if (!data) return apiError(request, "NOT_FOUND", "Profile was not found", 404);
  return success(request, data);
}
