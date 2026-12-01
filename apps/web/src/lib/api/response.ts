import type { ApiErrorCode } from "@finance-tracker/contracts";

export function requestId(request: Request): string {
  return request.headers.get("x-request-id")?.slice(0, 128) ?? crypto.randomUUID();
}

export function success<T>(request: Request, data: T, status = 200): Response {
  return Response.json(
    { success: true, data, meta: { request_id: requestId(request) } },
    { status, headers: { "Cache-Control": "private, no-store", "X-Request-ID": requestId(request) } },
  );
}

export function apiError(
  request: Request,
  code: ApiErrorCode,
  message: string,
  status: number,
  details: Record<string, unknown> = {},
): Response {
  const id = requestId(request);
  return Response.json(
    { success: false, error: { code, message, details }, meta: { request_id: id } },
    { status, headers: { "Cache-Control": "private, no-store", "X-Request-ID": id } },
  );
}
