import { redirect } from "next/navigation";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { SettingsForm } from "@/components/settings/settings-form";

export default async function SettingsPage() {
  const supabase = await createSupabaseServerClient();
  const { data: claimsData, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claimsData?.claims?.sub) redirect("/login");

  const userId = claimsData.claims.sub;
  const [userResult, profileResult, settingsResult, workspaceResult, telegramResult] = await Promise.all([
    supabase.auth.getUser(),
    supabase.from("profiles").select("full_name,display_name,status").eq("id", userId).maybeSingle(),
    supabase.from("user_settings").select("preferred_currency,timezone,language").eq("user_id", userId).maybeSingle(),
    supabase.from("workspace_members").select("workspace_id,workspaces(name,reporting_currency,timezone)").eq("user_id", userId).eq("status", "active").maybeSingle(),
    supabase.from("telegram_accounts").select("telegram_user_id,telegram_username,first_name,last_name,linked_at").eq("user_id", userId).eq("status", "active").order("linked_at", { ascending: false }).limit(1).maybeSingle(),
  ]);

  return (
    <SettingsForm
      initialEmail={userResult.data.user?.email ?? ""}
      initialName={profileResult.data?.full_name ?? ""}
      initialDisplayName={profileResult.data?.display_name ?? ""}
      initialCurrency={settingsResult.data?.preferred_currency ?? "BDT"}
      initialTimezone={settingsResult.data?.timezone ?? "Asia/Dhaka"}
      initialLanguage={settingsResult.data?.language ?? "en"}
      workspaceName={(workspaceResult.data?.workspaces as { name?: string } | null)?.name ?? "My Finance"}
      telegramAccount={telegramResult.data ?? null}
    />
  );
}
