from dataclasses import dataclass
from typing import Any

import httpx


class SupabaseAuthError(Exception):
    def __init__(self, kind: str) -> None:
        super().__init__("Supabase authentication request failed.")
        self.kind = kind


@dataclass(frozen=True)
class SupabaseIdentity:
    user_id: str
    access_token: str


class SupabaseAuthClient:
    def __init__(
        self,
        base_url: str,
        publishable_key: str,
        timeout_seconds: float = 10.0,
        client: httpx.AsyncClient | None = None,
    ) -> None:
        self._base_url = str(base_url).rstrip("/")
        self._publishable_key = publishable_key
        self._client = client or httpx.AsyncClient(timeout=httpx.Timeout(timeout_seconds))
        self._owns_client = client is None

    async def close(self) -> None:
        if self._owns_client:
            await self._client.aclose()

    async def request_otp(self, email: str) -> None:
        await self._post(
            "/auth/v1/otp",
            {"email": email, "create_user": True},
        )

    async def verify_otp(self, email: str, otp: str) -> SupabaseIdentity:
        data = await self._post(
            "/auth/v1/verify",
            {"email": email, "token": otp, "type": "email"},
            invalid_code=True,
        )
        if not isinstance(data, dict):
            raise SupabaseAuthError("invalid_response")

        access_token = data.get("access_token")
        user = data.get("user")
        user_id = user.get("id") if isinstance(user, dict) else None
        if not isinstance(access_token, str) or not access_token:
            raise SupabaseAuthError("invalid_response")
        if not isinstance(user_id, str) or not user_id:
            raise SupabaseAuthError("invalid_response")
        return SupabaseIdentity(user_id=user_id, access_token=access_token)

    async def ensure_profile(self, access_token: str) -> None:
        await self._post(
            "/rest/v1/rpc/ensure_authenticated_profile",
            {},
            access_token=access_token,
        )

    async def _post(
        self,
        path: str,
        body: dict[str, Any],
        *,
        access_token: str | None = None,
        invalid_code: bool = False,
    ) -> Any:
        headers = {
            "apikey": self._publishable_key,
            "Authorization": f"Bearer {access_token or self._publishable_key}",
            "Content-Type": "application/json",
        }
        try:
            response = await self._client.post(
                f"{self._base_url}{path}",
                json=body,
                headers=headers,
            )
        except httpx.HTTPError as error:
            raise SupabaseAuthError("unavailable") from error

        if response.is_error:
            if response.status_code == 429:
                raise SupabaseAuthError("rate_limited")
            if invalid_code and response.status_code in (400, 422):
                raise SupabaseAuthError("invalid_code")
            if response.status_code in (400, 422):
                raise SupabaseAuthError("invalid_request")
            raise SupabaseAuthError("provider_error")

        try:
            return response.json()
        except ValueError as error:
            raise SupabaseAuthError("invalid_response") from error
