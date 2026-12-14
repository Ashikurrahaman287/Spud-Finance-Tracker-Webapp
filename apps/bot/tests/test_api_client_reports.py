import asyncio
import json

import httpx
import pytest

from finance_tracker_bot.services.api_client import BackendApiClient, BackendApiError


def _activity_page(
    *,
    offset: int,
    count: int,
    total: int,
    has_more: bool,
    snapshot_at: str = "2026-09-30T18:00:00+00:00",
) -> dict[str, object]:
    return {
        "period": "month",
        "timezone": "Asia/Dhaka",
        "from_date": "2026-09-01",
        "through_date": "2026-09-30",
        "snapshot_at": snapshot_at,
        "total_records": total,
        "has_more": has_more,
        "records": [
            {
                "record_id": str(index),
                "kind": "transaction",
                "occurred_at": f"2026-09-{index % 30 + 1:02d}T00:00:00+06:00",
            }
            for index in range(offset, offset + count)
        ],
        "currencies": [{"currency_code": "BDT"}],
        "accounts": [],
    }


def test_financial_activity_fetches_all_pages_with_one_snapshot() -> None:
    async def run_test() -> None:
        requests: list[dict[str, object]] = []

        async def handler(request: httpx.Request) -> httpx.Response:
            payload = json.loads(request.content)
            requests.append(payload)
            if payload["offset"] == 0:
                page = _activity_page(offset=0, count=250, total=251, has_more=True)
            else:
                page = _activity_page(
                    offset=250,
                    count=1,
                    total=251,
                    has_more=False,
                    snapshot_at=payload["snapshot_at"],
                )
            return httpx.Response(200, json={"success": True, "data": page})

        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        api = BackendApiClient("https://example.test", "x" * 32, 5, client=client)
        try:
            result = await api.financial_activity(73, "month", "2026-09-01")
        finally:
            await client.aclose()

        assert len(requests) == 2
        assert requests[0]["offset"] == 0
        assert requests[1]["offset"] == 250
        assert requests[0]["snapshot_at"] is None
        assert requests[1]["snapshot_at"] == "2026-09-30T18:00:00+00:00"
        assert len(result["records"]) == 251
        assert result["records"][0]["record_id"] == "0"
        assert result["records"][-1]["record_id"] == "250"

    asyncio.run(run_test())


@pytest.mark.parametrize(
    "last_page",
    [
        _activity_page(offset=250, count=0, total=251, has_more=False),
        _activity_page(
            offset=250,
            count=1,
            total=251,
            has_more=False,
            snapshot_at="2026-10-01T00:00:00+00:00",
        ),
    ],
)
def test_financial_activity_rejects_missing_or_inconsistent_pages(
    last_page: dict[str, object],
) -> None:
    async def run_test() -> None:
        async def handler(request: httpx.Request) -> httpx.Response:
            payload = json.loads(request.content)
            if payload["offset"] == 0:
                page = _activity_page(offset=0, count=250, total=251, has_more=True)
            else:
                page = last_page
            return httpx.Response(200, json={"success": True, "data": page})

        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        api = BackendApiClient("https://example.test", "x" * 32, 5, client=client)
        try:
            with pytest.raises(BackendApiError):
                await api.financial_activity(73, "month", "2026-09-01")
        finally:
            await client.aclose()

    asyncio.run(run_test())


def test_financial_activity_rejects_reports_beyond_delivery_limit() -> None:
    async def run_test() -> None:
        async def handler(_request: httpx.Request) -> httpx.Response:
            page = _activity_page(offset=0, count=0, total=50_001, has_more=True)
            return httpx.Response(200, json={"success": True, "data": page})

        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        api = BackendApiClient("https://example.test", "x" * 32, 5, client=client)
        try:
            with pytest.raises(BackendApiError, match="too many records"):
                await api.financial_activity(73, "month", "2026-09-01")
        finally:
            await client.aclose()

    asyncio.run(run_test())


def test_financial_activity_rejects_duplicate_rows_across_pages() -> None:
    async def run_test() -> None:
        async def handler(request: httpx.Request) -> httpx.Response:
            payload = json.loads(request.content)
            if payload["offset"] == 0:
                page = _activity_page(offset=0, count=250, total=251, has_more=True)
            else:
                page = _activity_page(offset=250, count=1, total=251, has_more=False)
                page["records"][0]["record_id"] = "249"
            return httpx.Response(200, json={"success": True, "data": page})

        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        api = BackendApiClient("https://example.test", "x" * 32, 5, client=client)
        try:
            with pytest.raises(BackendApiError, match="duplicate"):
                await api.financial_activity(73, "month", "2026-09-01")
        finally:
            await client.aclose()

    asyncio.run(run_test())
