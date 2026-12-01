import { apiError, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  const url = new URL(request.url);
  const from = url.searchParams.get("from") ?? "";
  const to = url.searchParams.get("to") ?? "";
  if ((from && !/^\d{4}-\d{2}-\d{2}$/.test(from)) || (to && !/^\d{4}-\d{2}-\d{2}$/.test(to))) {
    return apiError(request, "VALIDATION_ERROR", "Invalid report date range", 400);
  }

  const supabase = await createSupabaseServerClient();
  const { data: membership } = await supabase.from("workspace_members").select("workspace_id").eq("user_id", userId).eq("status", "active").limit(1).maybeSingle();
  if (!membership) return success(request, { income: [], expenses: [], net_cash_flow: [] });

  let query = supabase.from("transactions").select("transaction_type,amount_minor,currency_code").eq("workspace_id", membership.workspace_id).eq("status", "posted").in("transaction_type", ["income", "expense"]);
  if (from) query = query.gte("transaction_date", `${from}T00:00:00.000Z`);
  if (to) query = query.lte("transaction_date", `${to}T23:59:59.999Z`);
  const { data, error } = await query;
  if (error) return apiError(request, "INTERNAL_ERROR", "Report could not be generated", 500);

  const income: Record<string, number> = {};
  const expenses: Record<string, number> = {};
  for (const transaction of data ?? []) {
    const target = transaction.transaction_type === "income" ? income : expenses;
    target[transaction.currency_code] = (target[transaction.currency_code] ?? 0) + transaction.amount_minor;
  }
  const currencies = [...new Set([...Object.keys(income), ...Object.keys(expenses)])].sort();
  const net_cash_flow = currencies.map((currency) => ({ currency_code: currency, amount_minor: (income[currency] ?? 0) - (expenses[currency] ?? 0) }));
  return success(request, {
    income: currencies.filter((currency) => income[currency] !== undefined).map((currency) => ({ currency_code: currency, amount_minor: income[currency] })),
    expenses: currencies.filter((currency) => expenses[currency] !== undefined).map((currency) => ({ currency_code: currency, amount_minor: expenses[currency] })),
    net_cash_flow,
  });
}
