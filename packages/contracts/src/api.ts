export type ApiMeta = { request_id: string };

export type ApiSuccess<T> = {
  success: true;
  data: T;
  meta: ApiMeta;
};

export type ApiErrorCode =
  | "VALIDATION_ERROR"
  | "UNAUTHENTICATED"
  | "FORBIDDEN"
  | "NOT_FOUND"
  | "CONFLICT"
  | "RATE_LIMITED"
  | "INTERNAL_ERROR";

export type ApiError = {
  success: false;
  error: {
    code: ApiErrorCode;
    message: string;
    details: Record<string, unknown>;
  };
  meta: ApiMeta;
};

export type Pagination = {
  limit: number;
  next_cursor: string | null;
};

export type ProfileContract = {
  id: string;
  full_name: string | null;
  status: "active" | "suspended" | "deletion_pending";
};

export type SettingsContract = {
  preferred_currency: string;
  timezone: string;
  date_format: "iso" | "dmy" | "mdy";
  language: string;
};
