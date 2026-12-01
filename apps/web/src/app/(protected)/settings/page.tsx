import { redirect } from "next/navigation";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { SettingsForm } from "@/components/settings/settings-form";

export default async function SettingsPage() {
  const supabase = await createSupabaseServerClient();
  const { data: claimsData, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claimsData?.claims?.sub) redirect("/login");

  const userId = claimsData.claims.sub;
  const [profileResult, settingsResult, workspaceResult] = await Promise.all([
    supabase.from("profiles").select("full_name,status").eq("id", userId).maybeSingle(),
    supabase.from("user_settings").select("preferred_currency,timezone,language").eq("user_id", userId).maybeSingle(),
    supabase.from("workspace_members").select("workspace_id,workspaces(name,reporting_currency,timezone)").eq("user_id", userId).eq("status", "active").maybeSingle(),
  ]);

  return (
    <SettingsForm
      initialName={profileResult.data?.full_name ?? ""}
      initialCurrency={settingsResult.data?.preferred_currency ?? "BDT"}
      initialTimezone={settingsResult.data?.timezone ?? "Asia/Dhaka"}
      initialLanguage={settingsResult.data?.language ?? "en"}
      workspaceName={(workspaceResult.data?.workspaces as { name?: string } | null)?.name ?? "My Finance"}
    />
  );
}
