import { apiError, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  const url = new URL(request.url);
  const from = url.searchParams.get("from");
  const to = url.searchParams.get("to");
  const requestedPeriod = url.searchParams.get("period");
  const period = from || to ? "custom" : requestedPeriod ?? "last30";
  const isValidDate = (value: string | null) => {
    if (!value || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
    const parsed = new Date(`${value}T00:00:00.000Z`);
    return Number.isFinite(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
  };
  if (
    !["today", "last7", "last30", "custom"].includes(period) ||
    (period === "custom" && (!isValidDate(from) || !isValidDate(to))) ||
    (period === "custom" && from !== null && to !== null && from > to)
  ) {
    return apiError(request, "VALIDATION_ERROR", "Invalid report date range", 400);
  }

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.rpc("get_workspace_financial_report", {
    p_period: period,
    p_from_date: period === "custom" ? from : null,
    p_through_date: period === "custom" ? to : null,
  });
  if (error) return apiError(request, "CONFLICT", "Report could not be generated for this workspace", 409);
  return success(request, data);
}
