import { apiError, success } from "@/lib/api/response";
import { getAuthenticatedUserId } from "@/lib/api/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

const currencies = new Set(["BDT", "USD", "EUR", "GBP", "INR", "AED", "SGD", "MYR", "JPY", "CAD", "AUD"]);

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  const userId = await getAuthenticatedUserId();
  if (!userId) return apiError(request, "UNAUTHENTICATED", "Authentication is required", 401);

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase
    .from("user_settings")
    .select("preferred_currency,timezone,date_format,language")
    .eq("user_id", userId)
    .maybeSingle();
  if (error) return apiError(request, "INTERNAL_ERROR", "Settings could not be retrieved", 500);
  if (!data) return apiError(request, "NOT_FOUND", "Settings were not found", 404);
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
  const value = body as { preferred_currency?: unknown; timezone?: unknown; date_format?: unknown; language?: unknown };
  if (value.preferred_currency !== undefined && (typeof value.preferred_currency !== "string" || !currencies.has(value.preferred_currency))) {
    return apiError(request, "VALIDATION_ERROR", "Unsupported preferred currency", 400);
  }
  if (value.timezone !== undefined && (typeof value.timezone !== "string" || value.timezone.length > 100)) {
    return apiError(request, "VALIDATION_ERROR", "Invalid timezone", 400);
  }
  if (value.date_format !== undefined && !["iso", "dmy", "mdy"].includes(String(value.date_format))) {
    return apiError(request, "VALIDATION_ERROR", "Invalid date format", 400);
  }
  if (value.language !== undefined && !["en", "bn"].includes(String(value.language))) {
    return apiError(request, "VALIDATION_ERROR", "Invalid language", 400);
  }

  const update: Record<string, unknown> = {};
  if (typeof value.preferred_currency === "string") update.preferred_currency = value.preferred_currency;
  if (typeof value.timezone === "string") update.timezone = value.timezone;
  if (typeof value.date_format === "string") update.date_format = value.date_format;
  if (typeof value.language === "string") update.language = value.language;
  if (Object.keys(update).length === 0) {
    return apiError(request, "VALIDATION_ERROR", "At least one setting must be supplied", 400);
  }

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase
    .from("user_settings")
    .update(update)
    .eq("user_id", userId)
    .select("preferred_currency,timezone,date_format,language")
    .maybeSingle();
  if (error) return apiError(request, "INTERNAL_ERROR", "Settings could not be updated", 500);
  return success(request, data);
}
