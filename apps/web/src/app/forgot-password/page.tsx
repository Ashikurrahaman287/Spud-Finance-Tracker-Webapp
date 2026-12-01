import { AuthForm } from "@/components/auth/auth-form";

type ForgotPasswordPageProps = {
  searchParams: Promise<{ status?: string }>;
};

export default async function ForgotPasswordPage({ searchParams }: ForgotPasswordPageProps) {
  const { status } = await searchParams;
  const initialNotice = status === "link-invalid"
    ? "That recovery link is invalid or expired. Request another recovery email."
    : undefined;

  return <AuthForm mode="forgot-password" initialNotice={initialNotice} />;
}
