import { apiError, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

export async function POST(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  let body: unknown;
  try { body = await request.json(); } catch { return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400); }
  if (!body || typeof body !== "object" || Array.isArray(body)) return apiError(request, "VALIDATION_ERROR", "The submitted information is invalid", 400);

  const v = body as { workspace_id?: unknown; source_account_id?: unknown; destination_account_id?: unknown; amount_minor?: unknown; transaction_date?: unknown; description?: unknown };
  if (typeof v.workspace_id !== "string" || typeof v.source_account_id !== "string" || typeof v.destination_account_id !== "string" || v.source_account_id === v.destination_account_id || typeof v.amount_minor !== "number" || !Number.isSafeInteger(v.amount_minor) || v.amount_minor < 1) {
    return apiError(request, "VALIDATION_ERROR", "Invalid transfer values", 400);
  }
  const idempotencyKey = request.headers.get("idempotency-key")?.trim();
  if (!idempotencyKey || idempotencyKey.length > 200) return apiError(request, "VALIDATION_ERROR", "An idempotency key is required", 400);
  const date = typeof v.transaction_date === "string" ? new Date(v.transaction_date) : new Date();
  if (Number.isNaN(date.getTime())) return apiError(request, "VALIDATION_ERROR", "Invalid transfer date", 400);

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.rpc("post_transfer", {
    p_workspace_id: v.workspace_id,
    p_source_account_id: v.source_account_id,
    p_destination_account_id: v.destination_account_id,
    p_amount_minor: v.amount_minor,
    p_transaction_date: date.toISOString(),
    p_description: typeof v.description === "string" ? v.description : "",
    p_idempotency_key: idempotencyKey,
  });
  if (error) {
    return apiError(request, "CONFLICT", "Transfer could not be posted; accounts must be active, authorized, and same-currency", 409);
  }
  return success(request, { id: data }, 201);
}
