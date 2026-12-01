import { apiError, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.from("profiles").select("id,full_name,status").eq("id", userId).maybeSingle();
  if (error) return apiError(request, "INTERNAL_ERROR", "Profile could not be retrieved", 500);
  if (!data) return apiError(request, "NOT_FOUND", "Profile was not found", 404);
  return success(request, data);
}

export async function PATCH(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  let body: unknown;
  try {
    body = await request.json();
  } catch {
    return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400);
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400);
  }
  const { full_name } = body as { full_name?: unknown };
  if (typeof full_name !== "string" || full_name.trim().length < 2 || full_name.trim().length > 120) {
    return apiError(request, "VALIDATION_ERROR", "Full name must contain 2 to 120 characters", 400);
  }

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase
    .from("profiles")
    .update({ full_name: full_name.trim() })
    .eq("id", userId)
    .select("id,full_name,status")
    .maybeSingle();
  if (error) return apiError(request, "INTERNAL_ERROR", "Profile could not be updated", 500);
  return success(request, data);
}
