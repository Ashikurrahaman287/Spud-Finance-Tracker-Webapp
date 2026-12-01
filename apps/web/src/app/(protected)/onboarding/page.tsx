import { redirect } from "next/navigation";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import { OnboardingForm } from "@/components/settings/onboarding-form";

export default async function OnboardingPage() {
  const supabase = await createSupabaseServerClient();
  const { data: claimsData, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claimsData?.claims?.sub) redirect("/login");

  const userId = claimsData.claims.sub;
  const [profileResult, settingsResult] = await Promise.all([
    supabase.from("profiles").select("full_name,onboarding_status").eq("id", userId).maybeSingle(),
    supabase.from("user_settings").select("preferred_currency,timezone,language").eq("user_id", userId).maybeSingle(),
  ]);

  return (
    <OnboardingForm
      initialName={profileResult.data?.full_name ?? ""}
      initialCurrency={settingsResult.data?.preferred_currency ?? "BDT"}
      initialTimezone={settingsResult.data?.timezone ?? "Asia/Dhaka"}
      initialLanguage={settingsResult.data?.language ?? "en"}
      onboardingStatus={profileResult.data?.onboarding_status ?? "pending"}
    />
  );
}
