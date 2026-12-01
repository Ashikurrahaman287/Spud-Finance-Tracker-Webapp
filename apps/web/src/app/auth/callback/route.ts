import { NextResponse, type NextRequest } from "next/server";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { isSupabaseConfigured } from "@/lib/supabase/config";

function localRedirect(request: NextRequest, path: string) {
  return NextResponse.redirect(new URL(path, request.url));
}

export async function GET(request: NextRequest) {
  if (!isSupabaseConfigured()) {
    return localRedirect(request, "/login?status=unconfigured");
  }

  const url = new URL(request.url);
  if (url.searchParams.has("error") || url.searchParams.has("error_description")) {
    return localRedirect(request, "/login?status=link-invalid");
  }

  const code = url.searchParams.get("code");
  if (!code) {
    return localRedirect(request, "/login?status=link-invalid");
  }

  const supabase = await createSupabaseServerClient();
  const { error: exchangeError } = await supabase.auth.exchangeCodeForSession(code);
  if (exchangeError) {
    return localRedirect(request, "/login?status=link-invalid");
  }

  const { data: claimsData, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claimsData?.claims?.sub) {
    return localRedirect(request, "/login?status=link-invalid");
  }

  const { data: userData, error: userError } = await supabase.auth.getUser();
  if (userError || !userData.user) {
    return localRedirect(request, "/login?status=link-invalid");
  }

  const metadataName = userData.user.user_metadata?.full_name;
  const profile: { id: string; full_name?: string } = { id: userData.user.id };
  if (typeof metadataName === "string" && metadataName.trim()) {
    profile.full_name = metadataName.trim().slice(0, 120);
  }
  const { error: profileError } = await supabase.from("profiles").upsert(
    profile,
    { onConflict: "id", ignoreDuplicates: true },
  );
  if (profileError) {
    return localRedirect(request, "/login?status=profile-unavailable");
  }

  const requestedPath = url.searchParams.get("next");
  const destination = requestedPath === "/reset-password" ? "/reset-password" : "/dashboard";
  return localRedirect(request, destination);
}
