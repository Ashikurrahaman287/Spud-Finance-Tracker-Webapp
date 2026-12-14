import asyncio
import json
import time
from types import SimpleNamespace
from unittest.mock import AsyncMock

import httpx
import pytest
from aiogram.fsm.context import FSMContext
from aiogram.fsm.storage.base import StorageKey
from aiogram.fsm.storage.memory import MemoryStorage

from finance_tracker_bot.routers.auth import (
    AuthFlow,
    cancel_authentication,
    is_valid_email,
    is_valid_otp,
    receive_email,
    receive_otp,
    resend,
    start,
)
from finance_tracker_bot.services.api_client import BackendApiClient, BackendApiError
from finance_tracker_bot.services.supabase_auth import (
    SupabaseAuthClient,
    SupabaseAuthError,
    SupabaseIdentity,
)


async def _state(current: object, data: dict[str, object] | None = None) -> FSMContext:
    state = FSMContext(
        storage=MemoryStorage(),
        key=StorageKey(bot_id=1, chat_id=2, user_id=3),
    )
    if data:
        await state.set_data(data)
    if current is not None:
        await state.set_state(current)
    return state


def _message(text: str = "", telegram_user_id: int = 91) -> SimpleNamespace:
    return SimpleNamespace(
        text=text,
        chat=SimpleNamespace(type="private"),
        from_user=SimpleNamespace(
            id=telegram_user_id,
            username="spud_user",
            first_name="Spud",
            last_name="User",
        ),
        answer=AsyncMock(),
    )


def test_email_and_otp_validation() -> None:
    assert is_valid_email(" User@Example.COM ")
    assert not is_valid_email("not-an-email")
    assert is_valid_otp("12345678")
    assert not is_valid_otp("123456")
    assert not is_valid_otp("12345")
    assert not is_valid_otp("1234567")
    assert not is_valid_otp("123456789")


def test_supabase_auth_client_requests_and_verifies_otp() -> None:
    async def run_test() -> None:
        requests: list[httpx.Request] = []

        def handler(request: httpx.Request) -> httpx.Response:
            requests.append(request)
            if request.url.path == "/auth/v1/otp":
                return httpx.Response(200, json={})
            if request.url.path == "/auth/v1/verify":
                return httpx.Response(
                    200,
                    json={"access_token": "access-token", "user": {"id": "user-id"}},
                )
            if request.url.path == "/rest/v1/rpc/ensure_authenticated_profile":
                return httpx.Response(200, json="user-id")
            raise AssertionError(f"Unexpected path: {request.url.path}")

        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        auth = SupabaseAuthClient(
            "https://project.supabase.co",
            "sb_publishable_test",
            client=client,
        )

        await auth.request_otp("user@example.com")
        identity = await auth.verify_otp("user@example.com", "12345678")
        await auth.ensure_profile(identity.access_token)

        otp_request = requests[0]
        assert json.loads(otp_request.content) == {
            "email": "user@example.com",
            "create_user": True,
        }
        assert otp_request.headers["apikey"] == "sb_publishable_test"
        assert otp_request.headers["authorization"] == "Bearer sb_publishable_test"

        verify_request = requests[1]
        assert json.loads(verify_request.content) == {
            "email": "user@example.com",
            "token": "12345678",
            "type": "email",
        }
        assert identity == SupabaseIdentity(
            user_id="user-id",
            access_token="access-token",
        )
        assert requests[2].headers["authorization"] == "Bearer access-token"

    asyncio.run(run_test())


def test_supabase_auth_client_maps_invalid_otp() -> None:
    async def run_test() -> None:
        def handler(_request: httpx.Request) -> httpx.Response:
            return httpx.Response(400, json={"message": "invalid"})

        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        auth = SupabaseAuthClient(
            "https://project.supabase.co",
            "sb_publishable_test",
            client=client,
        )

        with pytest.raises(SupabaseAuthError) as caught:
            await auth.verify_otp("user@example.com", "000000")

        assert caught.value.kind == "invalid_code"

    asyncio.run(run_test())


def test_backend_api_status_and_pairing_token_requests() -> None:
    async def run_test() -> None:
        requests: list[httpx.Request] = []

        def handler(request: httpx.Request) -> httpx.Response:
            requests.append(request)
            if request.url.path == "/api/internal/bot/v1/status":
                return httpx.Response(
                    200,
                    json={"success": True, "data": {"linked": True, "user_id": "user-id"}},
                )
            if request.url.path == "/api/v1/telegram/pairing":
                return httpx.Response(
                    200,
                    json={"success": True, "data": {"token": "a" * 64}},
                )
            raise AssertionError(f"Unexpected path: {request.url.path}")

        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        api = BackendApiClient(
            "https://app.example",
            "a" * 32,
            10,
            client=client,
        )

        status = await api.auth_status(91)
        pairing = await api.issue_pairing_token("access-token")

        assert status == {"linked": True, "user_id": "user-id"}
        assert pairing["token"] == "a" * 64
        assert requests[0].headers["x-bot-signature"]
        assert requests[1].headers["authorization"] == "Bearer access-token"

    asyncio.run(run_test())


def test_pairing_token_api_error_preserves_status_without_provider_details() -> None:
    async def run_test() -> None:
        client = httpx.AsyncClient(
            transport=httpx.MockTransport(
                lambda _request: httpx.Response(
                    503,
                    json={"error": {"message": "internal database details"}},
                )
            )
        )
        api = BackendApiClient(
            "https://app.example",
            "a" * 32,
            10,
            client=client,
        )

        with pytest.raises(BackendApiError) as caught:
            await api.issue_pairing_token("access-token")

        assert caught.value.status_code == 503
        assert "internal database details" not in str(caught.value)

    asyncio.run(run_test())


def test_start_requests_email_for_unlinked_user_and_restores_linked_user() -> None:
    async def run_test() -> None:
        state = await _state(None)
        api = SimpleNamespace(
            auth_status=AsyncMock(return_value={"linked": False}),
        )
        message = _message()

        await start(message, state, api)

        assert await state.get_state() == AuthFlow.email
        assert "email address" in message.answer.await_args.args[0]

        linked_state = await _state(None)
        api.auth_status.return_value = {"linked": True, "user_id": "user-id"}
        linked_message = _message()
        await start(linked_message, linked_state, api)

        assert await linked_state.get_state() is None
        assert "already verified" in linked_message.answer.await_args.args[0]

    asyncio.run(run_test())


def test_email_request_moves_to_otp_and_verification_links_same_user() -> None:
    async def run_test() -> None:
        state = await _state(AuthFlow.email)
        auth = SimpleNamespace(
            request_otp=AsyncMock(),
            verify_otp=AsyncMock(
                return_value=SupabaseIdentity(
                    user_id="user-id",
                    access_token="access-token",
                )
            ),
            ensure_profile=AsyncMock(),
        )
        api = SimpleNamespace(
            issue_pairing_token=AsyncMock(return_value={"token": "a" * 64}),
            pair=AsyncMock(return_value={"linked": True, "user_id": "user-id"}),
        )

        await receive_email(_message(" User@Example.COM "), state, auth)
        assert await state.get_state() == AuthFlow.otp
        auth.request_otp.assert_awaited_once_with("user@example.com")

        await receive_otp(_message("12345678"), state, auth, api)

        assert await state.get_state() is None
        auth.verify_otp.assert_awaited_once_with("user@example.com", "12345678")
        auth.ensure_profile.assert_awaited_once_with("access-token")
        api.issue_pairing_token.assert_awaited_once_with("access-token")
        api.pair.assert_awaited_once_with(
            "a" * 64,
            91,
            "spud_user",
            "Spud",
            "User",
        )

    asyncio.run(run_test())


def test_pairing_failure_clears_consumed_otp_state() -> None:
    async def run_test() -> None:
        state = await _state(
            AuthFlow.otp,
            {"email": "user@example.com", "attempts": 0},
        )
        auth = SimpleNamespace(
            verify_otp=AsyncMock(
                return_value=SupabaseIdentity(
                    user_id="user-id",
                    access_token="access-token",
                )
            ),
            ensure_profile=AsyncMock(),
        )
        api = SimpleNamespace(
            issue_pairing_token=AsyncMock(
                side_effect=BackendApiError("Telegram account linking is unavailable.", status_code=503)
            ),
            pair=AsyncMock(),
        )
        message = _message("12345678")

        await receive_otp(message, state, auth, api)

        assert await state.get_state() is None
        assert "Use /login to request a fresh code." in message.answer.await_args.args[0]
        api.pair.assert_not_awaited()

    asyncio.run(run_test())


def test_account_link_conflict_is_explained_without_leaving_otp_state() -> None:
    async def run_test() -> None:
        state = await _state(
            AuthFlow.otp,
            {"email": "user@example.com", "attempts": 0},
        )
        auth = SimpleNamespace(
            verify_otp=AsyncMock(
                return_value=SupabaseIdentity(
                    user_id="user-id",
                    access_token="access-token",
                )
            ),
            ensure_profile=AsyncMock(),
        )
        api = SimpleNamespace(
            issue_pairing_token=AsyncMock(return_value={"token": "a" * 64}),
            pair=AsyncMock(
                side_effect=BackendApiError(
                    "This Telegram account is already linked to another account.",
                    status_code=409,
                )
            ),
        )
        message = _message("12345678")

        await receive_otp(message, state, auth, api)

        assert await state.get_state() is None
        assert "already linked to another account" in message.answer.await_args.args[0]

    asyncio.run(run_test())


def test_invalid_otp_keeps_authentication_pending() -> None:
    async def run_test() -> None:
        state = await _state(
            AuthFlow.otp,
            {"email": "user@example.com", "attempts": 0},
        )
        auth = SimpleNamespace(
            verify_otp=AsyncMock(
                side_effect=SupabaseAuthError("invalid_code"),
            )
        )
        api = SimpleNamespace()
        message = _message("00000000")

        await receive_otp(message, state, auth, api)

        assert await state.get_state() == AuthFlow.otp
        assert "invalid or expired" in message.answer.await_args.args[0]

    asyncio.run(run_test())


def test_resend_cooldown_and_authentication_cancellation() -> None:
    async def run_test() -> None:
        state = await _state(
            AuthFlow.otp,
            {
                "email": "user@example.com",
                "requested_at": time.time(),
                "attempts": 0,
            },
        )
        auth = SimpleNamespace(request_otp=AsyncMock())
        message = _message()

        await resend(message, state, auth)
        auth.request_otp.assert_not_awaited()
        assert "wait" in message.answer.await_args.args[0]

        await cancel_authentication(_message(), state)
        assert await state.get_state() is None

    asyncio.run(run_test())
