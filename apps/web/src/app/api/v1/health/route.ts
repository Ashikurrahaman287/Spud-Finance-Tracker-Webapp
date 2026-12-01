import { success } from "@/lib/api/response";

export const dynamic = "force-dynamic";

export async function GET(request: Request) {
  return success(request, { status: "ok", service: "finance-tracker-web" });
}
