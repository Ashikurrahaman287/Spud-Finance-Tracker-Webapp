import { apiError, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  const url = new URL(request.url);
  const rawFrom = url.searchParams.get("from") ?? "";
  const rawTo = url.searchParams.get("to") ?? "";
  if (rawFrom && !/^\d{4}-\d{2}-\d{2}$/.test(rawFrom)) return apiError(request, "VALIDATION_ERROR", "Invalid from date", 400);
  if (rawTo && !/^\d{4}-\d{2}-\d{2}$/.test(rawTo)) return apiError(request, "VALIDATION_ERROR", "Invalid to date", 400);
  if (rawFrom && rawTo && rawFrom > rawTo) return apiError(request, "VALIDATION_ERROR", "Date range is invalid", 400);

  const supabase = await createSupabaseServerClient();
  const { data: membership, error: membershipError } = await supabase
    .from("workspace_members")
    .select("workspace_id")
    .eq("user_id", userId)
    .eq("status", "active")
    .order("joined_at", { ascending: true })
    .limit(1)
    .maybeSingle();
  if (membershipError) return apiError(request, "INTERNAL_ERROR", "Dashboard could not be loaded", 500);
  if (!membership) return success(request, { workspace: null, accounts: [], income: [], expenses: [], recent_transactions: [] });

  const workspaceId = membership.workspace_id;
  const { data: accounts, error: accountsError } = await supabase
    .from("financial_accounts")
    .select("id,name,account_type,account_class,currency_code,opening_balance_minor,is_active")
    .eq("workspace_id", workspaceId)
    .eq("is_active", true)
    .order("created_at", { ascending: true });
  if (accountsError) return apiError(request, "INTERNAL_ERROR", "Dashboard could not be loaded", 500);

  const summaries = [];
  for (const account of accounts ?? []) {
    const { data } = await supabase.rpc("get_account_balance", { p_account_id: account.id });
    summaries.push({ ...account, balance_minor: typeof data === "number" ? data : account.opening_balance_minor });
  }

  let transactionQuery = supabase
    .from("transactions")
    .select("id,transaction_type,amount_minor,currency_code,transaction_date,description,status")
    .eq("workspace_id", workspaceId)
    .in("status", ["posted"])
    .neq("transaction_type", "transfer")
    .order("transaction_date", { ascending: false })
    .limit(100);
  if (rawFrom) transactionQuery = transactionQuery.gte("transaction_date", `${rawFrom}T00:00:00.000Z`);
  if (rawTo) transactionQuery = transactionQuery.lte("transaction_date", `${rawTo}T23:59:59.999Z`);
  const { data: transactions } = await transactionQuery;

  const income: Record<string, number> = {};
  const expenses: Record<string, number> = {};
  for (const transaction of transactions ?? []) {
    const target = transaction.transaction_type === "income" ? income : expenses;
    target[transaction.currency_code] = (target[transaction.currency_code] ?? 0) + transaction.amount_minor;
  }

  const recentQuery = supabase
    .from("transactions")
    .select("id,transaction_type,amount_minor,currency_code,transaction_date,description,status")
    .eq("workspace_id", workspaceId)
    .neq("status", "voided")
    .order("transaction_date", { ascending: false })
    .limit(10);
  const { data: recent } = await recentQuery;

  return success(request, {
    workspace: { id: workspaceId },
    accounts: summaries,
    income: Object.entries(income).map(([currency_code, amount_minor]) => ({ currency_code, amount_minor })),
    expenses: Object.entries(expenses).map(([currency_code, amount_minor]) => ({ currency_code, amount_minor })),
    recent_transactions: recent ?? [],
  });
}
