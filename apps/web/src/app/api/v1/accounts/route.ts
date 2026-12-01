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
  let query = supabase.from("financial_accounts").select("id,name,account_type,account_class,currency_code,opening_balance_minor,is_active,description,created_at").eq("workspace_id", membership.workspace_id).order("created_at", { ascending: true });
  if (!includeArchived) query = query.eq("is_active", true);
  const { data, error } = await query;
  if (error) return apiError(request, "INTERNAL_ERROR", "Accounts could not be retrieved", 500);

  const accounts = [];
  for (const account of data ?? []) {
    const { data: balance } = await supabase.rpc("get_account_balance", { p_account_id: account.id });
    accounts.push({ ...account, balance_minor: typeof balance === "number" ? balance : account.opening_balance_minor });
  }
  return success(request, accounts);
}

export async function POST(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  let body: unknown;
  try { body = await request.json(); } catch { return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400); }
  if (!body || typeof body !== "object" || Array.isArray(body)) return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400);

  const v = body as { workspace_id?: unknown; name?: unknown; account_type?: unknown; currency_code?: unknown; opening_balance_minor?: unknown; description?: unknown };
  const types = new Set(["cash","bank","mobile_wallet","savings","credit_card","liability","other_asset"]);
  if (typeof v.workspace_id !== "string" || typeof v.name !== "string" || v.name.trim().length < 1 || v.name.trim().length > 100 || typeof v.account_type !== "string" || !types.has(v.account_type) || typeof v.currency_code !== "string" || !/^[A-Z]{3}$/.test(v.currency_code) || typeof v.opening_balance_minor !== "number" || !Number.isSafeInteger(v.opening_balance_minor) || Math.abs(v.opening_balance_minor) > 9000000000000000) {
    return apiError(request, "VALIDATION_ERROR", "Invalid account values", 400);
  }

  const accountClass = v.account_type === "credit_card" || v.account_type === "liability" ? "liability" : "asset";
  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.rpc("create_financial_account", {
    p_workspace_id: v.workspace_id,
    p_name: v.name,
    p_account_type: v.account_type,
    p_account_class: accountClass,
    p_currency_code: v.currency_code,
    p_opening_balance_minor: v.opening_balance_minor,
    p_description: typeof v.description === "string" ? v.description : null,
    p_idempotency_key: request.headers.get("idempotency-key")?.slice(0, 200) ?? null,
  });
  if (error) return apiError(request, "CONFLICT", "Account could not be created", 409);
  return success(request, { id: data }, 201);
}

export async function PATCH(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  let body: unknown;
  try { body = await request.json(); } catch { return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400); }
  if (
    !body ||
    typeof body !== "object" ||
    Array.isArray(body) ||
    typeof (body as { account_id?: unknown }).account_id !== "string" ||
    typeof (body as { is_active?: unknown }).is_active !== "boolean"
  ) {
    return apiError(request, "VALIDATION_ERROR", "An account and active status are required", 400);
  }

  const { account_id, is_active } = body as { account_id: string; is_active: boolean };
  const supabase = await createSupabaseServerClient();
  const { error } = await supabase.rpc("set_financial_account_active", {
    p_account_id: account_id,
    p_is_active: is_active,
  });
  if (error) return apiError(request, "CONFLICT", "Account status could not be updated", 409);
  return success(request, { id: account_id, is_active });
}
