"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { createSupabaseBrowserClient } from "@/lib/supabase/client";

export function LogoutButton() {
  const router = useRouter();
  const [pending, setPending] = useState(false);
  const [errorMessage, setErrorMessage] = useState("");

  async function signOut() {
    setPending(true);
    setErrorMessage("");
    try {
      const supabase = createSupabaseBrowserClient();
      const { error } = await supabase.auth.signOut();
      if (error) {
        setErrorMessage("Could not sign out. Try again.");
        return;
      }
      router.replace("/login");
      router.refresh();
    } catch {
      setErrorMessage("Authentication is not configured in this environment.");
    } finally {
      setPending(false);
    }
  }

  return (
    <span className="logout-control">
      <button className="logout-button" disabled={pending} onClick={signOut} type="button">
        {pending ? "Signing out..." : "Sign out"}
      </button>
      {errorMessage && <span role="alert">{errorMessage}</span>}
    </span>
  );
}
