import { EmptyState } from "@/components/ui/primitives";

export default function TransactionsPage() {
  return (
    <section className="page-section">
      <p className="auth-eyebrow">Transaction history</p>
      <h1>Transactions</h1>
      <div className="transaction-toolbar">
        <span className="ui-badge ui-badge--success">Income</span>
        <span className="ui-badge ui-badge--error">Expense</span>
        <span className="ui-badge ui-badge--neutral">Transfer</span>
      </div>
      <div className="transaction-filters">
        <label>Type<select><option>All</option><option>Income</option><option>Expense</option><option>Transfer</option></select></label>
        <label>Search<input type="search" placeholder="Description" /></label>
      </div>
      <EmptyState title="No transactions yet" description="Income, expense, and transfer records will appear here after they are posted through the financial engine." />
    </section>
  );
}
