import { redirect } from "next/navigation";
import { EmptyState } from "@/components/ui/primitives";
import { CategoryManager } from "@/components/settings/category-manager";
import { createSupabaseServerClient } from "@/lib/supabase/server";

export default async function CategoriesPage() {
  const supabase = await createSupabaseServerClient();
  const { data: claimsData, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claimsData?.claims?.sub) redirect("/login");
  const { data: membership, error: membershipError } = await supabase
    .from("workspace_members")
    .select("workspace_id")
    .eq("user_id", claimsData.claims.sub)
    .eq("status", "active")
    .order("joined_at", { ascending: true })
    .limit(1)
    .maybeSingle();
  if (membershipError) {
    return <section className="page-section"><h1>Categories</h1><EmptyState title="Categories unavailable" description="Workspace categories could not be loaded." /></section>;
  }
  if (!membership) {
    return <section className="page-section"><h1>Categories</h1><EmptyState title="Workspace setup required" description="Complete onboarding before managing categories." /></section>;
  }
  const { data: categories, error } = await supabase
    .from("categories")
    .select("id,name,category_type,is_system,is_active")
    .eq("workspace_id", membership.workspace_id)
    .order("category_type", { ascending: true })
    .order("name", { ascending: true });
  if (error) {
    return <section className="page-section"><h1>Categories</h1><EmptyState title="Categories unavailable" description="Workspace categories could not be loaded." /></section>;
  }

  return (
    <section className="page-section">
      <p className="auth-eyebrow">Settings</p>
      <h1>Categories</h1>
      <CategoryManager workspaceId={membership.workspace_id} categories={categories ?? []} />
    </section>
  );
}
