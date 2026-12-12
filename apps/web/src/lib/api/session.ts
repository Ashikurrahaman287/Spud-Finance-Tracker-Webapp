import { createSupabaseServerClient } from "@/lib/supabase/server";
import { getBearerAccessToken } from "@/lib/supabase/config";
import { headers } from "next/headers";

export async function getAuthenticatedUserId(): Promise<string | null> {
  const authorization = (await headers()).get("authorization");
  const accessToken = getBearerAccessToken(authorization);
  if (authorization && !accessToken) return null;
  if (accessToken) {
    const supabase = await createSupabaseServerClient();
    const { data, error } = await supabase.auth.getUser(accessToken);
    return error || !data.user ? null : data.user.id;
  }

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.auth.getClaims();
  if (error || !data?.claims?.sub) return null;
  return data.claims.sub;
}
