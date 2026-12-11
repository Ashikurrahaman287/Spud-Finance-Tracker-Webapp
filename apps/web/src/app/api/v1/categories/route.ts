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
  let query = supabase.from("categories").select("id,name,category_type,icon,color,is_system,is_active").eq("workspace_id", membership.workspace_id).order("name", { ascending: true });
  if (!includeArchived) query = query.eq("is_active", true);
  const { data, error } = await query;
  if (error) return apiError(request, "INTERNAL_ERROR", "Categories could not be retrieved", 500);
  return success(request, data ?? []);
}

export async function POST(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);
  let body: unknown;
  try { body = await request.json(); } catch {
    return apiError(request, "VALIDATION_ERROR", "Invalid category values", 400);
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return apiError(request, "VALIDATION_ERROR", "Invalid category values", 400);
  }
  const value = body as { workspace_id?: unknown; name?: unknown; category_type?: unknown };
  if (
    typeof value.workspace_id !== "string" ||
    typeof value.name !== "string" || value.name.trim().length < 1 || value.name.trim().length > 80 ||
    (value.category_type !== "income" && value.category_type !== "expense")
  ) return apiError(request, "VALIDATION_ERROR", "Invalid category values", 400);

  const supabase = await createSupabaseServerClient();
  const { data: membership, error: membershipError } = await supabase
    .from("workspace_members")
    .select("role")
    .eq("workspace_id", value.workspace_id)
    .eq("user_id", userId)
    .eq("status", "active")
    .maybeSingle();
  if (membershipError) return apiError(request, "INTERNAL_ERROR", "Workspace access could not be verified", 500);
  if (!membership || !["owner", "editor"].includes(membership.role)) {
    return apiError(request, "FORBIDDEN", "Workspace editor permission required", 403);
  }
  const { data, error } = await supabase
    .from("categories")
    .insert({
      workspace_id: value.workspace_id,
      name: value.name.trim(),
      category_type: value.category_type,
    })
    .select("id,name,category_type,icon,color,is_system,is_active")
    .single();
  if (error) return apiError(request, "CONFLICT", "Category could not be created", 409);
  return success(request, data, 201);
}

export async function PATCH(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);
  let body: unknown;
  try { body = await request.json(); } catch {
    return apiError(request, "VALIDATION_ERROR", "Invalid category update", 400);
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return apiError(request, "VALIDATION_ERROR", "Invalid category update", 400);
  }
  const value = body as { workspace_id?: unknown; category_id?: unknown; name?: unknown; is_active?: unknown };
  if (
    typeof value.workspace_id !== "string" || typeof value.category_id !== "string" ||
    (value.name === undefined && value.is_active === undefined) ||
    (value.name !== undefined && (typeof value.name !== "string" || value.name.trim().length < 1 || value.name.trim().length > 80)) ||
    (value.is_active !== undefined && typeof value.is_active !== "boolean")
  ) return apiError(request, "VALIDATION_ERROR", "Invalid category update", 400);

  const supabase = await createSupabaseServerClient();
  const { data: membership } = await supabase
    .from("workspace_members")
    .select("role")
    .eq("workspace_id", value.workspace_id)
    .eq("user_id", userId)
    .eq("status", "active")
    .maybeSingle();
  if (!membership || !["owner", "editor"].includes(membership.role)) {
    return apiError(request, "FORBIDDEN", "Workspace editor permission required", 403);
  }
  const update: { name?: string; is_active?: boolean } = {};
  if (typeof value.name === "string") update.name = value.name.trim();
  if (typeof value.is_active === "boolean") update.is_active = value.is_active;
  const { data, error } = await supabase
    .from("categories")
    .update(update)
    .eq("id", value.category_id)
    .eq("workspace_id", value.workspace_id)
    .select("id,name,category_type,icon,color,is_system,is_active")
    .maybeSingle();
  if (error) return apiError(request, "CONFLICT", "Category could not be updated", 409);
  if (!data) return apiError(request, "NOT_FOUND", "Category was not found", 404);
  return success(request, data);
}
