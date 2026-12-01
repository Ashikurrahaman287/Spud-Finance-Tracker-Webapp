import { EmptyState } from "@/components/ui/primitives";

export default function PaymentMethodsPage() {
  return (
    <section className="page-section">
      <p className="auth-eyebrow">Settings</p>
      <h1>Payment methods</h1>
      <EmptyState title="No payment methods yet" description="Payment methods are separate display associations and remain connected to financial accounts only where explicitly configured." />
    </section>
  );
}
