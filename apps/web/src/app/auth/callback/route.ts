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

  const { error: profileError } = await supabase.rpc("ensure_authenticated_profile");
  if (profileError) {
    return localRedirect(request, "/login?status=profile-unavailable");
  }
  const metadataName = userData.user.user_metadata?.full_name;
  if (typeof metadataName === "string" && metadataName.trim()) {
    const { error: nameError } = await supabase
      .from("profiles")
      .update({ full_name: metadataName.trim().slice(0, 120) })
      .eq("id", userData.user.id);
    if (nameError) {
      return localRedirect(request, "/login?status=profile-unavailable");
    }
  }

  const requestedPath = url.searchParams.get("next");
  const destination = requestedPath === "/reset-password"
    ? "/reset-password"
    : requestedPath === "/onboarding"
      ? "/onboarding"
      : "/dashboard";
  return localRedirect(request, destination);
}
