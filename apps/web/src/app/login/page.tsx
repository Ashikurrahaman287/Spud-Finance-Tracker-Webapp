import { AuthForm } from "@/components/auth/auth-form";

type LoginPageProps = {
  searchParams: Promise<{ status?: string }>;
};

const notices: Record<string, string> = {
  "password-updated": "Your password was updated. Sign in with the new password.",
  "link-invalid": "That verification or recovery link is invalid or expired. Request a new link.",
  unconfigured: "Authentication is not configured in this environment yet.",
  "profile-unavailable": "Your account is verified, but profile setup could not finish. Contact support before retrying.",
};

export default async function LoginPage({ searchParams }: LoginPageProps) {
  const { status } = await searchParams;
  return <AuthForm mode="login" initialNotice={status ? notices[status] : undefined} />;
}
