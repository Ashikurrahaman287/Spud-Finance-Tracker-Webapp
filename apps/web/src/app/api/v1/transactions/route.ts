import { apiError, requestId, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";
const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
type TransactionHistoryRow = {
  id: string;
  transaction_type: string;
  amount_minor: number;
  currency_code: string;
  transaction_date: string;
  description: string | null;
  status: string;
  source: string;
  transaction_splits?: { category_id: string }[];
};

function localMidnightUtc(date: string, timezone: string): string {
  const [year, month, day] = date.split("-").map(Number);
  const targetUtc = Date.UTC(year, month - 1, day);
  let candidate = targetUtc;
  const formatter = new Intl.DateTimeFormat("en-CA", {
    timeZone: timezone || "UTC",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hourCycle: "h23",
  });
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const parts = Object.fromEntries(formatter.formatToParts(new Date(candidate)).map((part) => [part.type, part.value]));
    const representedUtc = Date.UTC(
      Number(parts.year),
      Number(parts.month) - 1,
      Number(parts.day),
      Number(parts.hour),
      Number(parts.minute),
      Number(parts.second),
    );
    const adjustment = representedUtc - candidate;
    if (adjustment === 0) break;
    candidate -= adjustment;
  }
  return new Date(candidate).toISOString();
}

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);
  const url = new URL(request.url);
  const cursor = url.searchParams.get("cursor");
  const workspaceId = url.searchParams.get("workspace_id");
  const limit = Math.min(100, Math.max(1, Number(url.searchParams.get("limit") ?? 25) || 25));
  const type = url.searchParams.get("type") ?? "";
  const status = url.searchParams.get("status") ?? "";
  const from = url.searchParams.get("from") ?? "";
  const to = url.searchParams.get("to") ?? "";
  const search = url.searchParams.get("search")?.trim().slice(0, 100) ?? "";
  const sort = url.searchParams.get("sort") ?? "newest";
  const categoryId = url.searchParams.get("category_id") ?? "";

  const supabase = await createSupabaseServerClient();
  if (workspaceId && !UUID_PATTERN.test(workspaceId)) return apiError(request, "VALIDATION_ERROR", "Invalid workspace", 400);
  let membershipQuery = supabase.from("workspace_members").select("workspace_id,workspaces(timezone)").eq("user_id", userId).eq("status", "active");
  if (workspaceId) membershipQuery = membershipQuery.eq("workspace_id", workspaceId);
  const { data: membership, error: membershipError } = await membershipQuery.order("joined_at", { ascending: true }).limit(1).maybeSingle();
  if (membershipError) return apiError(request, "INTERNAL_ERROR", "Workspace access could not be verified", 500);
  if (workspaceId && !membership) return apiError(request, "FORBIDDEN", "Workspace access is required", 403);
  if (!membership) return success(request, { items: [], next_cursor: null, limit });

  if (type && !["income", "expense", "transfer"].includes(type)) return apiError(request, "VALIDATION_ERROR", "Invalid transaction type", 400);
  if (status && !["posted", "reversed", "voided"].includes(status)) return apiError(request, "VALIDATION_ERROR", "Invalid transaction status", 400);
  if (from && !/^\d{4}-\d{2}-\d{2}$/.test(from)) return apiError(request, "VALIDATION_ERROR", "Invalid from date", 400);
  if (to && !/^\d{4}-\d{2}-\d{2}$/.test(to)) return apiError(request, "VALIDATION_ERROR", "Invalid to date", 400);
  if (from && to && from > to) return apiError(request, "VALIDATION_ERROR", "Invalid date range", 400);
  if (categoryId && !UUID_PATTERN.test(categoryId)) return apiError(request, "VALIDATION_ERROR", "Invalid category", 400);
  if (sort && !["newest", "oldest", "highest", "lowest"].includes(sort)) return apiError(request, "VALIDATION_ERROR", "Invalid sort", 400);

  const workspace = membership.workspaces as { timezone?: string } | null;
  const timezone = workspace?.timezone || "UTC";
  const transactionFields = "id,transaction_type,amount_minor,currency_code,transaction_date,description,status,source";
  let query = supabase.from("transactions").select(
    categoryId
      ? `${transactionFields},transaction_splits!inner(category_id)`
      : transactionFields,
    { count: "exact" },
  ).eq("workspace_id", membership.workspace_id);
  if (type) query = query.eq("transaction_type", type);
  if (status) query = query.eq("status", status);
  if (from) query = query.gte("transaction_date", localMidnightUtc(from, timezone));
  if (to) {
    const [year, month, day] = to.split("-").map(Number);
    const nextDay = new Date(Date.UTC(year, month - 1, day + 1)).toISOString().slice(0, 10);
    query = query.lt("transaction_date", localMidnightUtc(nextDay, timezone));
  }
  if (search) query = query.ilike("description", `%${search.replace(/[%_,]/g, "")}%`);
  if (categoryId) query = query.eq("transaction_splits.category_id", categoryId);
  if (sort === "oldest") query = query.order("transaction_date", { ascending: true }).order("id", { ascending: true });
  else if (sort === "highest") query = query.order("amount_minor", { ascending: false }).order("id", { ascending: false });
  else if (sort === "lowest") query = query.order("amount_minor", { ascending: true }).order("id", { ascending: true });
  else query = query.order("transaction_date", { ascending: false }).order("id", { ascending: false });
  query = query.limit(limit + 1);
  if (cursor) {
    const [cursorValue, id] = cursor.split("|");
    if (!cursorValue || !id || !UUID_PATTERN.test(id)) return apiError(request, "VALIDATION_ERROR", "Invalid pagination cursor", 400);
    if (sort === "highest" || sort === "lowest") {
      const amountMinor = Number(cursorValue);
      if (!Number.isSafeInteger(amountMinor)) return apiError(request, "VALIDATION_ERROR", "Invalid pagination cursor", 400);
      const operator = sort === "highest" ? "lt" : "gt";
      query = query.or(`amount_minor.${operator}.${amountMinor},and(amount_minor.eq.${amountMinor},id.${operator}.${id})`);
    } else {
      const cursorDate = new Date(cursorValue);
      if (!Number.isFinite(cursorDate.getTime())) return apiError(request, "VALIDATION_ERROR", "Invalid pagination cursor", 400);
      const operator = sort === "oldest" ? "gt" : "lt";
      query = query.or(`transaction_date.${operator}.${cursorValue},and(transaction_date.eq.${cursorValue},id.${operator}.${id})`);
    }
  }
  const { data, error } = await query;
  if (error) return apiError(request, "INTERNAL_ERROR", "Transactions could not be retrieved", 500);
  const items = ((data ?? []) as unknown as TransactionHistoryRow[]).slice(0, limit);
  const transactionIds = items.map((item) => item.id);
  const categoryNames = new Map<string, Set<string>>();
  if (transactionIds.length > 0) {
    const { data: splits, error: splitsError } = await supabase
      .from("transaction_splits")
      .select("transaction_id,category_id")
      .eq("workspace_id", membership.workspace_id)
      .in("transaction_id", transactionIds);
    if (splitsError) return apiError(request, "INTERNAL_ERROR", "Transaction details could not be retrieved", 500);
    const categoryIds = [...new Set((splits ?? []).map((split) => split.category_id))];
    if (categoryIds.length > 0) {
      const { data: categoryRows, error: categoryError } = await supabase
        .from("categories")
        .select("id,name")
        .eq("workspace_id", membership.workspace_id)
        .in("id", categoryIds);
      if (categoryError) return apiError(request, "INTERNAL_ERROR", "Transaction categories could not be retrieved", 500);
      const nameById = new Map((categoryRows ?? []).map((category) => [category.id, category.name]));
      for (const split of splits ?? []) {
        const categoryName = nameById.get(split.category_id);
        if (!categoryName) continue;
        const names = categoryNames.get(split.transaction_id) ?? new Set<string>();
        names.add(categoryName);
        categoryNames.set(split.transaction_id, names);
      }
    }
  }
  const itemsWithCategories = items.map((item) => {
    const transaction = { ...item };
    delete transaction.transaction_splits;
    return {
      ...transaction,
      category_names: [...(categoryNames.get(item.id) ?? [])],
    };
  });
  const last = items.at(-1);
  const cursorValue = last
    ? sort === "highest" || sort === "lowest"
      ? String(last.amount_minor)
      : last.transaction_date
    : null;
  return success(request, { items: itemsWithCategories, next_cursor: data && data.length > limit && last && cursorValue ? `${cursorValue}|${last.id}` : null, limit });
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
  const isDateOnly = /^\d{4}-\d{2}-\d{2}$/.test(v.transaction_date);
  const date = isDateOnly ? new Date(`${v.transaction_date}T00:00:00.000Z`) : new Date(v.transaction_date);
  if (!Number.isFinite(date.getTime()) || (isDateOnly && date.toISOString().slice(0, 10) !== v.transaction_date)) {
    return apiError(request, "VALIDATION_ERROR", "Invalid transaction date", 400);
  }

  const supabase = await createSupabaseServerClient();
  const { data: membership, error: membershipError } = await supabase
    .from("workspace_members")
    .select("role,workspaces(timezone)")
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
  const workspace = membership.workspaces as { timezone?: string } | null;
  const transactionDate = isDateOnly
    ? localMidnightUtc(v.transaction_date, workspace?.timezone || "UTC")
    : date.toISOString();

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
  if (new Date(transactionDate) < new Date(account.opening_at)) {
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
    p_transaction_date: transactionDate,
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

export async function PATCH(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);
  let body: unknown;
  try { body = await request.json(); } catch {
    return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400);
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400);
  }
  const value = body as Record<string, unknown>;
  const idempotencyKey = request.headers.get("idempotency-key")?.trim();
  if (
    typeof value.workspace_id !== "string" || !UUID_PATTERN.test(value.workspace_id) ||
    typeof value.transaction_id !== "string" || !UUID_PATTERN.test(value.transaction_id) ||
    typeof value.account_id !== "string" || !UUID_PATTERN.test(value.account_id) ||
    (value.category_id !== undefined && value.category_id !== null && (typeof value.category_id !== "string" || !UUID_PATTERN.test(value.category_id))) ||
    (value.transaction_type !== "income" && value.transaction_type !== "expense") ||
    typeof value.amount_minor !== "number" || !Number.isSafeInteger(value.amount_minor) || value.amount_minor < 1 || value.amount_minor > 9_000_000_000_000_000 ||
    typeof value.currency_code !== "string" || !/^[A-Z]{3}$/.test(value.currency_code) ||
    typeof value.transaction_date !== "string" || !Number.isFinite(new Date(value.transaction_date).getTime()) ||
    (value.description !== undefined && (typeof value.description !== "string" || value.description.length > 500)) ||
    !idempotencyKey || idempotencyKey.length > 150
  ) return apiError(request, "VALIDATION_ERROR", "Invalid transaction correction", 400);

  const supabase = await createSupabaseServerClient();
  const { data: membership, error: membershipError } = await supabase
    .from("workspace_members")
    .select("workspaces(timezone)")
    .eq("workspace_id", value.workspace_id)
    .eq("user_id", userId)
    .eq("status", "active")
    .maybeSingle();
  if (membershipError) return apiError(request, "INTERNAL_ERROR", "Workspace access could not be verified", 500);
  if (!membership) return apiError(request, "FORBIDDEN", "Workspace access is required", 403);
  const correctionIsDateOnly = /^\d{4}-\d{2}-\d{2}$/.test(value.transaction_date);
  const correctionDate = new Date(value.transaction_date);
  if (!Number.isFinite(correctionDate.getTime()) || (correctionIsDateOnly && correctionDate.toISOString().slice(0, 10) !== value.transaction_date)) {
    return apiError(request, "VALIDATION_ERROR", "Invalid transaction date", 400);
  }
  const workspace = membership.workspaces as { timezone?: string } | null;
  const correctionDateIso = correctionIsDateOnly
    ? localMidnightUtc(value.transaction_date, workspace?.timezone || "UTC")
    : correctionDate.toISOString();
  const splits = typeof value.category_id === "string"
    ? [{ category_id: value.category_id, amount_minor: value.amount_minor, description: typeof value.description === "string" ? value.description : "", split_order: 1 }]
    : [];
  const { data, error } = await supabase.rpc("correct_income_expense", {
    p_workspace_id: value.workspace_id,
    p_original_transaction_id: value.transaction_id,
    p_account_id: value.account_id,
    p_transaction_type: value.transaction_type,
    p_amount_minor: value.amount_minor,
    p_currency_code: value.currency_code,
    p_transaction_date: correctionDateIso,
    p_description: typeof value.description === "string" ? value.description.trim() : "",
    p_idempotency_key: idempotencyKey,
    p_splits: splits,
  });
  if (error) return apiError(request, "CONFLICT", "Transaction correction could not be completed", 409);
  return success(request, data);
}

export async function DELETE(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);
  let body: unknown;
  try { body = await request.json(); } catch {
    return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400);
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400);
  }
  const value = body as Record<string, unknown>;
  const idempotencyKey = request.headers.get("idempotency-key")?.trim();
  if (
    typeof value.workspace_id !== "string" || !UUID_PATTERN.test(value.workspace_id) ||
    typeof value.transaction_id !== "string" || !UUID_PATTERN.test(value.transaction_id) ||
    typeof value.reason !== "string" || value.reason.trim().length < 1 || value.reason.length > 500 ||
    !idempotencyKey || idempotencyKey.length > 200
  ) return apiError(request, "VALIDATION_ERROR", "A transaction and reversal reason are required", 400);

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.rpc("reverse_transaction", {
    p_workspace_id: value.workspace_id,
    p_transaction_id: value.transaction_id,
    p_reason: value.reason.trim(),
    p_idempotency_key: idempotencyKey,
  });
  if (error) return apiError(request, "CONFLICT", "Transaction could not be reversed", 409);
  return success(request, { reversal_id: data });
}
