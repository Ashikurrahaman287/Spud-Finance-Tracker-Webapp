import { redirect } from "next/navigation";
import { FinancialReports } from "@/components/reports/financial-reports";
import { createSupabaseServerClient } from "@/lib/supabase/server";

type ReportsPageProps = {
  searchParams: Promise<{ period?: string; from?: string; to?: string }>;
};

export default async function ReportsPage({ searchParams }: ReportsPageProps) {
  const params = await searchParams;
  const supabase = await createSupabaseServerClient();
  const { data: claims, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claims?.claims?.sub) redirect("/login");
  const from = params.from ?? null;
  const through = params.to ?? null;
  const period = from || through ? "custom" : params.period ?? "last30";
  const { data, error } = await supabase.rpc("get_workspace_financial_report", {
    p_period: period,
    p_from_date: period === "custom" ? from : null,
    p_through_date: period === "custom" ? through : null,
  });

  return (
    <section className="page-section">
      <p className="auth-eyebrow">Financial reports</p>
      <h1>Reports</h1>
      {error ? (
        <p className="auth-message auth-message--error" role="alert">Report unavailable. Check your workspace and date range.</p>
      ) : (
        <FinancialReports initialReport={data as never} />
      )}
    </section>
  );
}
