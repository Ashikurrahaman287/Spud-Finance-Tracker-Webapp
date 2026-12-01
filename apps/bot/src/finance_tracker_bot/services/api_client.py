import httpx


class BackendApiClient:
    def __init__(self, base_url: str, secret: str, timeout_seconds: float) -> None:
        self._base_url = str(base_url).rstrip("/")
        self._secret = secret
        self._client = httpx.AsyncClient(
            timeout=httpx.Timeout(timeout_seconds),
            headers={"X-Bot-Service-Secret": secret},
        )

    async def close(self) -> None:
        await self._client.aclose()

    async def health(self) -> bool:
        try:
            response = await self._client.get(f"{self._base_url}/api/v1/health")
            return response.status_code == 200
        except httpx.HTTPError:
            return False
