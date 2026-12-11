import { redirect } from "next/navigation";

export default function LegacyPasswordRecoveryPage() {
  redirect("/login?status=passwordless-only");
}