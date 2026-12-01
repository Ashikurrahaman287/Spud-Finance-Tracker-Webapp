import { apiError, requestId, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);
  const url = new URL(request.url);
  const cursor = url.searchParams.get("cursor");
  const limit = Math.min(100, Math.max(1, Number(url.searchParams.get("limit") ?? 25) || 25));
  const type = url.searchParams.get("type") ?? "";
  const status = url.searchParams.get("status") ?? "";
  const from = url.searchParams.get("from") ?? "";
  const to = url.searchParams.get("to") ?? "";
  const search = url.searchParams.get("search")?.trim().slice(0, 100) ?? "";
  const sort = url.searchParams.get("sort") ?? "newest";

  const supabase = await createSupabaseServerClient();
  const { data: membership } = await supabase.from("workspace_members").select("workspace_id").eq("user_id", userId).eq("status", "active").limit(1).maybeSingle();
  if (!membership) return success(request, { items: [], next_cursor: null, limit });

  if (type && !["income", "expense", "transfer"].includes(type)) return apiError(request, "VALIDATION_ERROR", "Invalid transaction type", 400);
  if (status && !["posted", "reversed", "voided"].includes(status)) return apiError(request, "VALIDATION_ERROR", "Invalid transaction status", 400);
  if (from && !/^\d{4}-\d{2}-\d{2}$/.test(from)) return apiError(request, "VALIDATION_ERROR", "Invalid from date", 400);
  if (to && !/^\d{4}-\d{2}-\d{2}$/.test(to)) return apiError(request, "VALIDATION_ERROR", "Invalid to date", 400);
  if (sort && !["newest", "oldest", "highest", "lowest"].includes(sort)) return apiError(request, "VALIDATION_ERROR", "Invalid sort", 400);

  let query = supabase.from("transactions").select("id,transaction_type,amount_minor,currency_code,transaction_date,description,status,source", { count: "exact" }).eq("workspace_id", membership.workspace_id);
  if (type) query = query.eq("transaction_type", type);
  if (status) query = query.eq("status", status);
  if (from) query = query.gte("transaction_date", `${from}T00:00:00.000Z`);
  if (to) query = query.lte("transaction_date", `${to}T23:59:59.999Z`);
  if (search) query = query.ilike("description", `%${search.replace(/[%_,]/g, "")}%`);
  if (sort === "oldest") query = query.order("transaction_date", { ascending: true }).order("id", { ascending: true });
  else if (sort === "highest") query = query.order("amount_minor", { ascending: false }).order("id", { ascending: false });
  else if (sort === "lowest") query = query.order("amount_minor", { ascending: true }).order("id", { ascending: true });
  else query = query.order("transaction_date", { ascending: false }).order("id", { ascending: false });
  query = query.limit(limit + 1);
  if (cursor) {
    const [date, id] = cursor.split("|");
    if (!date || !id) return apiError(request, "VALIDATION_ERROR", "Invalid pagination cursor", 400);
    query = query.lt("transaction_date", date).or(`transaction_date.lt.${date},and(transaction_date.eq.${date},id.lt.${id})`);
  }
  const { data, error } = await query;
  if (error) return apiError(request, "INTERNAL_ERROR", "Transactions could not be retrieved", 500);
  const items = (data ?? []).slice(0, limit);
  const last = items.at(-1);
  return success(request, { items, next_cursor: data && data.length > limit && last ? `${last.transaction_date}|${last.id}` : null, limit });
}

export async function POST(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  let body: unknown;
  try { body = await request.json(); } catch { return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400); }
  if (!body || typeof body !== "object" || Array.isArray(body)) return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400);

  const v = body as { workspace_id?: unknown; account_id?: unknown; transaction_type?: unknown; amount_minor?: unknown; currency_code?: unknown; transaction_date?: unknown; description?: unknown; category_id?: unknown };
  if (typeof v.workspace_id !== "string" || typeof v.account_id !== "string" || (v.category_id !== undefined && typeof v.category_id !== "string") || (v.transaction_type !== "income" && v.transaction_type !== "expense") || typeof v.amount_minor !== "number" || !Number.isSafeInteger(v.amount_minor) || v.amount_minor < 1 || typeof v.currency_code !== "string" || !/^[A-Z]{3}$/.test(v.currency_code) || typeof v.transaction_date !== "string" || (v.description !== undefined && (typeof v.description !== "string" || v.description.length > 500))) {
    return apiError(request, "VALIDATION_ERROR", "Invalid transaction values", 400);
  }
  const idempotencyKey = request.headers.get("idempotency-key")?.trim();
  if (!idempotencyKey || idempotencyKey.length > 200) return apiError(request, "VALIDATION_ERROR", "An idempotency key is required", 400);
  const date = new Date(v.transaction_date);
  if (Number.isNaN(date.getTime())) return apiError(request, "VALIDATION_ERROR", "Invalid transaction date", 400);

  const supabase = await createSupabaseServerClient();
  const { data: membership, error: membershipError } = await supabase
    .from("workspace_members")
    .select("role")
    .eq("workspace_id", v.workspace_id)
    .eq("user_id", userId)
    .eq("status", "active")
    .maybeSingle();
  if (membershipError) {
    console.error("[transactions] workspace membership lookup failed", {
      request_id: requestId(request),
      code: membershipError.code,
    });
    return apiError(request, "INTERNAL_ERROR", "Workspace access could not be verified", 500);
  }
  if (!membership || !["owner", "editor"].includes(membership.role)) {
    return apiError(request, "FORBIDDEN", "You need editor access to this workspace to add transactions", 403);
  }

  const { data: account, error: accountError } = await supabase
    .from("financial_accounts")
    .select("is_active,currency_code,opening_at")
    .eq("id", v.account_id)
    .eq("workspace_id", v.workspace_id)
    .maybeSingle();
  if (accountError) {
    console.error("[transactions] account lookup failed", {
      request_id: requestId(request),
      code: accountError.code,
    });
    return apiError(request, "INTERNAL_ERROR", "The selected account could not be verified", 500);
  }
  if (!account || !account.is_active) {
    return apiError(request, "VALIDATION_ERROR", "The selected account is not active in this workspace", 400);
  }
  if (account.currency_code !== v.currency_code) {
    return apiError(request, "VALIDATION_ERROR", "The transaction currency must match the selected account currency", 400);
  }
  if (date < new Date(account.opening_at)) {
    return apiError(request, "VALIDATION_ERROR", "Choose a transaction date on or after this account's opening date", 400);
  }

  if (typeof v.category_id === "string") {
    const { data: category, error: categoryError } = await supabase
      .from("categories")
      .select("category_type,is_active")
      .eq("id", v.category_id)
      .eq("workspace_id", v.workspace_id)
      .maybeSingle();
    if (categoryError) {
      console.error("[transactions] category lookup failed", {
        request_id: requestId(request),
        code: categoryError.code,
      });
      return apiError(request, "INTERNAL_ERROR", "The selected category could not be verified", 500);
    }
    if (!category || !category.is_active || category.category_type !== v.transaction_type) {
      return apiError(request, "VALIDATION_ERROR", "Choose an active category for this transaction type, or select no category", 400);
    }
  }

  const splits = typeof v.category_id === "string"
    ? [{ category_id: v.category_id, amount_minor: v.amount_minor, description: typeof v.description === "string" ? v.description : "", split_order: 1 }]
    : [];
  const { data, error } = await supabase.rpc("post_income_expense", {
    p_workspace_id: v.workspace_id,
    p_account_id: v.account_id,
    p_transaction_type: v.transaction_type,
    p_amount_minor: v.amount_minor,
    p_currency_code: v.currency_code,
    p_transaction_date: date.toISOString(),
    p_description: typeof v.description === "string" ? v.description : "",
    p_notes: null,
    p_idempotency_key: idempotencyKey,
    p_splits: splits,
    p_payment_method_id: null,
  });
  if (error) {
    const id = requestId(request);
    console.error("[transactions] post_income_expense failed", {
      request_id: id,
      code: error.code,
      message: error.message.slice(0, 300),
    });
    if (error.message.includes("Transaction date precedes account opening date")) {
      return apiError(request, "VALIDATION_ERROR", "Choose a transaction date on or after this account's opening date", 400);
    }
    if (error.message.includes("Active account with matching workspace and currency is required")) {
      return apiError(request, "VALIDATION_ERROR", "Choose an active account in your workspace with the matching currency", 400);
    }
    if (error.message.includes("Split categories must be active")) {
      return apiError(request, "VALIDATION_ERROR", "Choose an active category for this transaction type, or select no category", 400);
    }
    if (error.message.includes("Workspace editor permission required")) {
      return apiError(request, "FORBIDDEN", "You need editor access to this workspace to add transactions", 403);
    }
    if (error.code === "P0002") {
      return apiError(request, "CONFLICT", "The transaction was rejected because required workspace or account setup is missing", 409);
    }
    if (error.code === "42501") {
      return apiError(request, "FORBIDDEN", "Your workspace does not allow you to add this transaction", 403);
    }
    if (error.code === "22003" || error.code === "22023") {
      return apiError(request, "VALIDATION_ERROR", "The amount, currency precision, or transaction details are not valid", 400);
    }
    return apiError(request, "CONFLICT", `Transaction could not be posted. Reference: ${id}`, 409);
  }
  return success(request, { id: data }, 201);
}
