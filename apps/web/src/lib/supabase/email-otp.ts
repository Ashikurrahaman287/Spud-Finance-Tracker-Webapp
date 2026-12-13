import type { SupabaseClient } from "@supabase/supabase-js";

export const EMAIL_PATTERN = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
export const OTP_PATTERN = /^\d{6}$/;

export function normalizeEmail(value: string): string {
  return value.trim().toLowerCase();
}

export function isValidEmail(value: string): boolean {
  const normalized = normalizeEmail(value);
  return EMAIL_PATTERN.test(normalized) && normalized.length <= 254;
}

export function isValidOtp(value: string): boolean {
  return OTP_PATTERN.test(value.trim());
}

export function requestEmailOtp(
  supabase: SupabaseClient,
  email: string,
  shouldCreateUser: boolean,
) {
  return supabase.auth.signInWithOtp({
    email,
    options: { shouldCreateUser },
  });
}

export function verifyEmailOtp(
  supabase: SupabaseClient,
  email: string,
  otp: string,
) {
  return supabase.auth.verifyOtp({
    email,
    token: otp,
    type: "email",
  });
}
