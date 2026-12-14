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
