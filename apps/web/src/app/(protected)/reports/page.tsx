import { EmptyState } from "@/components/ui/primitives";

export default function ReportsPage() {
  return (
    <section className="page-section">
      <p className="auth-eyebrow">Financial reports</p>
      <h1>Reports</h1>
      <EmptyState title="No report data yet" description="Income and expense reports will appear separately by currency when posted financial activity is available. Transfers are excluded." />
    </section>
  );
}
