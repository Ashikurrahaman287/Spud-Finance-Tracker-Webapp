import { EmailOtpAuthForm } from "@/components/auth/email-otp-auth-form";

type LoginPageProps = {
  searchParams: Promise<{ status?: string }>;
};

const notices: Record<string, string> = {
  "link-invalid": "That verification or recovery link is invalid or expired. Request a new link.",
  unconfigured: "Authentication is not configured in this environment yet.",
  "profile-unavailable": "Your email is verified, but account setup could not finish. Retry after setup is restored.",
};

export default async function LoginPage({ searchParams }: LoginPageProps) {
  const { status } = await searchParams;
  return <EmailOtpAuthForm mode="login" initialNotice={status ? notices[status] : undefined} />;
}
