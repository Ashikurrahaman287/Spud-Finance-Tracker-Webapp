import { EmptyState } from "@/components/ui/primitives";

export default function CategoriesPage() {
  return (
    <section className="page-section">
      <p className="auth-eyebrow">Settings</p>
      <h1>Categories</h1>
      <EmptyState title="No category setup yet" description="Workspace categories are available through the existing category schema and will be managed with full CRUD in the next category workflow." />
    </section>
  );
}
