import Link from "next/link";
import { redirect } from "next/navigation";
import { DebtCreditManager } from "@/components/finance/debt-credit-manager";
import { EmptyState } from "@/components/ui/primitives";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export default async function DebtsPage() {
  const supabase = await createSupabaseServerClient();
  const { data: claims, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claims?.claims?.sub) redirect("/login");
  const [membershipResult, settingsResult] = await Promise.all([
    supabase.from("workspace_members").select("workspace_id,workspaces(timezone)").eq("user_id", claims.claims.sub).eq("status", "active").order("joined_at", { ascending: true }).limit(1).maybeSingle(),
    supabase.from("user_settings").select("preferred_currency").eq("user_id", claims.claims.sub).maybeSingle(),
  ]);
  if (membershipResult.error || settingsResult.error) {
    return <section className="page-section"><h1>Debt</h1><EmptyState title="Debt records unavailable" description="Your workspace or preferences could not be loaded." /></section>;
  }
  if (!membershipResult.data) {
    return <section className="page-section"><h1>Debt</h1><EmptyState title="Workspace setup required" description="Complete onboarding before recording debt." /><Link className="ui-button ui-button--primary page-action-link" href="/onboarding">Continue setup</Link></section>;
  }
  const workspace = membershipResult.data.workspaces as { timezone?: string } | null;
  return (
    <section className="page-section">
      <p className="auth-eyebrow">Money you owe</p>
      <h1>Debt</h1>
      <DebtCreditManager recordType="debt" workspaceId={membershipResult.data.workspace_id} currency={settingsResult.data?.preferred_currency ?? "BDT"} timezone={workspace?.timezone ?? "UTC"} />
    </section>
  );
}
