import hashlib
import hmac
import json
import re
import time
import uuid
from typing import Any
from urllib.parse import urlsplit

import httpx


_UUID_PATTERN = re.compile(
    r"^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$",
    re.IGNORECASE,
)
_MAX_FINANCIAL_REPORT_RECORDS = 50_000
_FINANCIAL_ACTIVITY_PAGE_SIZE = 250


def _is_uuid(value: str) -> bool:
    return _UUID_PATTERN.fullmatch(value) is not None


class BackendApiError(Exception):
    def __init__(self, message: str, *, status_code: int | None = None) -> None:
        super().__init__(message)
        self.status_code = status_code


class BackendApiClient:
    def __init__(
        self,
        base_url: str,
        secret: str,
        timeout_seconds: float,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        self._base_url = str(base_url).rstrip("/")
        self._secret = secret.encode("utf-8")
        self._client = client or httpx.AsyncClient(timeout=httpx.Timeout(timeout_seconds))
        self._owns_client = client is None

    async def close(self) -> None:
        if self._owns_client:
            await self._client.aclose()

    async def health(self) -> bool:
        try:
            response = await self._client.get(f"{self._base_url}/api/v1/health")
            return response.status_code == 200
        except httpx.HTTPError:
            return False

    async def pair(
        self,
        token: str,
        telegram_user_id: int,
        telegram_username: str | None,
        first_name: str | None,
        last_name: str | None,
    ) -> dict[str, Any]:
        return await self._post(
            "/api/internal/bot/v1/pair",
            {
                "token": token,
                "telegram_user_id": telegram_user_id,
                "telegram_username": telegram_username,
                "first_name": first_name,
                "last_name": last_name,
            },
        )

    async def auth_status(self, telegram_user_id: int) -> dict[str, Any]:
        return await self._post(
            "/api/internal/bot/v1/status",
            {"telegram_user_id": telegram_user_id},
        )

    async def issue_pairing_token(self, access_token: str) -> dict[str, Any]:
        try:
            response = await self._client.post(
                f"{self._base_url}/api/v1/telegram/pairing",
                content=b"{}",
                headers={
                    "Authorization": f"Bearer {access_token}",
                    "Content-Type": "application/json",
                },
            )
        except httpx.HTTPError as error:
            raise BackendApiError("Finance Tracker backend is unavailable.") from error

        try:
            result = response.json()
        except ValueError as error:
            raise BackendApiError("Finance Tracker backend returned an invalid response.") from error

        if response.is_error or not isinstance(result, dict) or result.get("success") is not True:
            raise BackendApiError(
                "Telegram account linking is unavailable.",
                status_code=response.status_code,
            )
        data = result.get("data")
        if not isinstance(data, dict) or not isinstance(data.get("token"), str):
            raise BackendApiError(
                "Finance Tracker backend returned an invalid response.",
                status_code=response.status_code,
            )
        return data

    async def record_transaction(
        self,
        telegram_user_id: int,
        transaction_type: str,
        amount: str,
        category: str,
        description: str,
        transaction_date: str,
        draft_id: str,
    ) -> dict[str, Any]:
        result = await self._post(
            "/api/internal/bot/v1/transactions",
            {
                "telegram_user_id": telegram_user_id,
                "transaction_type": transaction_type,
                "amount": amount,
                "category": category,
                "description": description,
                "transaction_date": transaction_date,
                "draft_id": draft_id,
            },
        )
        transaction_id = result.get("transaction_id")
        amount_minor = result.get("amount_minor")
        if (
            not isinstance(transaction_id, str)
            or not _is_uuid(transaction_id)
            or not isinstance(result.get("currency_code"), str)
            or re.fullmatch(r"[A-Z]{3}", result["currency_code"]) is None
            or not isinstance(amount_minor, int)
            or isinstance(amount_minor, bool)
            or amount_minor <= 0
            or not isinstance(result.get("duplicate"), bool)
        ):
            raise BackendApiError(
                "Finance Tracker backend could not confirm transaction persistence."
            )
        return result

    async def categories(self, telegram_user_id: int, transaction_type: str) -> dict[str, Any]:
        return await self._post(
            "/api/internal/bot/v1/categories",
            {"telegram_user_id": telegram_user_id, "transaction_type": transaction_type},
        )

    async def debt_credit(
        self,
        telegram_user_id: int,
        action: str,
        record_type: str,
        **details: Any,
    ) -> dict[str, Any]:
        return await self._post(
            "/api/internal/bot/v1/debt-credit",
            {
                "telegram_user_id": telegram_user_id,
                "action": action,
                "record_type": record_type,
                **details,
            },
        )

    async def summary(self, telegram_user_id: int, period: str) -> dict[str, Any]:
        return await self._post(
            "/api/internal/bot/v1/summary",
            {"telegram_user_id": telegram_user_id, "period": period},
        )

    async def financial_activity(
        self,
        telegram_user_id: int,
        period: str,
        month_start: str | None = None,
    ) -> dict[str, Any]:
        if period not in {"today", "last7", "last30", "month"}:
            raise BackendApiError("The requested financial report period is invalid.")
        if (period == "month") != (month_start is not None):
            raise BackendApiError("The requested financial report month is invalid.")

        result: dict[str, Any] | None = None
        records: list[dict[str, Any]] = []
        snapshot_at: str | None = None
        total_records: int | None = None
        offset = 0
        seen_records: set[tuple[str, str]] = set()

        while True:
            page = await self._post(
                "/api/internal/bot/v1/activity",
                {
                    "telegram_user_id": telegram_user_id,
                    "period": period,
                    "month_start": month_start,
                    "offset": offset,
                    "limit": _FINANCIAL_ACTIVITY_PAGE_SIZE,
                    "snapshot_at": snapshot_at,
                },
            )
            page_records = page.get("records")
            page_total = page.get("total_records")
            page_snapshot = page.get("snapshot_at")
            has_more = page.get("has_more")
            currencies = page.get("currencies")
            accounts = page.get("accounts")
            if (
                not isinstance(page_records, list)
                or not all(isinstance(item, dict) for item in page_records)
                or len(page_records) > _FINANCIAL_ACTIVITY_PAGE_SIZE
                or not all(
                    isinstance(item.get("record_id"), str)
                    and isinstance(item.get("kind"), str)
                    for item in page_records
                )
                or not isinstance(page_total, int)
                or isinstance(page_total, bool)
                or page_total < 0
                or page_total > _MAX_FINANCIAL_REPORT_RECORDS
                or not isinstance(page_snapshot, str)
                or not isinstance(has_more, bool)
                or not isinstance(currencies, list)
                or not all(isinstance(item, dict) for item in currencies)
                or not isinstance(accounts, list)
                or not all(isinstance(item, dict) for item in accounts)
            ):
                if isinstance(page_total, int) and page_total > _MAX_FINANCIAL_REPORT_RECORDS:
                    raise BackendApiError(
                        "This report contains too many records to deliver safely in one file."
                    )
                raise BackendApiError(
                    "Finance Tracker returned an invalid financial activity response."
                )

            if result is None:
                result = page
                snapshot_at = page_snapshot
                total_records = page_total
            elif page_snapshot != snapshot_at or page_total != total_records:
                raise BackendApiError(
                    "Financial activity changed while the report was loading. Please retry."
                )

            if not page_records and has_more:
                raise BackendApiError(
                    "Finance Tracker returned an incomplete financial activity page."
                )
            for record in page_records:
                record_key = (record["kind"], record["record_id"])
                if record_key in seen_records:
                    raise BackendApiError(
                        "Finance Tracker returned duplicate financial activity rows."
                    )
                seen_records.add(record_key)
            records.extend(page_records)
            if len(records) > _MAX_FINANCIAL_REPORT_RECORDS:
                raise BackendApiError(
                    "This report contains too many records to deliver safely in one file."
                )

            if not has_more:
                if len(records) != total_records:
                    raise BackendApiError(
                        "Finance Tracker returned an incomplete financial activity report."
                    )
                break

            offset += len(page_records)
            if offset >= _MAX_FINANCIAL_REPORT_RECORDS:
                raise BackendApiError(
                    "This report contains too many records to deliver safely in one file."
                )

        if result is None:
            raise BackendApiError("Finance Tracker returned an empty financial activity response.")
        result["records"] = records
        return result

    async def _post(self, path: str, payload: dict[str, Any]) -> dict[str, Any]:
        body = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        timestamp = str(int(time.time()))
        nonce = str(uuid.uuid4())
        url = f"{self._base_url}{path}"
        parsed_url = urlsplit(url)
        path_and_query = parsed_url.path + (f"?{parsed_url.query}" if parsed_url.query else "")
        body_hash = hashlib.sha256(body).hexdigest()
        canonical = f"{timestamp}\n{nonce}\nPOST\n{path_and_query}\n{body_hash}".encode("utf-8")
        signature = hmac.new(self._secret, canonical, hashlib.sha256).hexdigest()

        try:
            response = await self._client.post(
                url,
                content=body,
                headers={
                    "Content-Type": "application/json",
                    "X-Bot-Timestamp": timestamp,
                    "X-Bot-Nonce": nonce,
                    "X-Bot-Signature": signature,
                },
            )
        except httpx.HTTPError as error:
            raise BackendApiError("Finance Tracker backend is unavailable.") from error

        try:
            result = response.json()
        except ValueError as error:
            raise BackendApiError("Finance Tracker backend returned an invalid response.") from error

        if response.is_error or not isinstance(result, dict) or result.get("success") is not True:
            error_body = result.get("error") if isinstance(result, dict) else None
            message = error_body.get("message") if isinstance(error_body, dict) else None
            raise BackendApiError(
                message if isinstance(message, str) else "Finance Tracker request could not be completed.",
                status_code=response.status_code,
            )
        data = result.get("data")
        if not isinstance(data, dict):
            raise BackendApiError("Finance Tracker backend returned an invalid response.")
        return data
