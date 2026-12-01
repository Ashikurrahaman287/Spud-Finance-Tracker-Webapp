import { EmptyState } from "@/components/ui/primitives";

export default function AccountsPage() {
  return (
    <section className="page-section">
      <p className="auth-eyebrow">Private accounts</p>
      <h1>Accounts</h1>
      <div className="account-list">
        <EmptyState title="No accounts yet" description="Create a cash, bank, wallet, savings, or liability account to begin tracking ledger balances." />
      </div>
    </section>
  );
}
