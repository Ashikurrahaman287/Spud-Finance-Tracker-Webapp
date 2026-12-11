import { redirect } from "next/navigation";
import { cookies } from "next/headers";
import type { ReactNode } from "react";
import { AppShell } from "@/components/layout/app-shell";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { isSupabaseConfigured } from "@/lib/supabase/config";

export default async function ProtectedLayout({ children }: Readonly<{ children: ReactNode }>) {
  await cookies();

  if (!isSupabaseConfigured()) {
    redirect("/login?status=unconfigured");
  }

  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.auth.getClaims();
  if (error || !data?.claims?.sub) {
    redirect("/login");
  }

  const profileSupabase = await createSupabaseServerClient();
  const { data: profile } = await profileSupabase
    .from("profiles")
    .select("full_name,display_name")
    .eq("id", data.claims.sub)
    .maybeSingle();

  return (
    <AppShell
      title="Finance workspace"
      displayName={profile?.display_name?.trim() || profile?.full_name?.trim() || "Finance Tracker user"}
    >
      {children}
    </AppShell>
  );
}
