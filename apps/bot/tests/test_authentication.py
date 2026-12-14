import asyncio
import hashlib
import hmac
import json
import time
import uuid
from types import SimpleNamespace
from unittest.mock import AsyncMock

import httpx
import pytest
from aiogram.fsm.context import FSMContext
from aiogram.fsm.storage.base import StorageKey
from aiogram.fsm.storage.memory import MemoryStorage

from finance_tracker_bot.routers import health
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


def test_transaction_request_is_signed_and_requires_persisted_transaction_id() -> None:
    async def run_test() -> None:
        requests: list[httpx.Request] = []
        transaction_id = "25000000-0000-4000-8000-000000000001"

        def handler(request: httpx.Request) -> httpx.Response:
            requests.append(request)
            return httpx.Response(
                201,
                json={
                    "success": True,
                    "data": {
                        "transaction_id": transaction_id,
                        "currency_code": "BDT",
                        "amount_minor": 1250,
                        "duplicate": False,
                    },
                },
            )

        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        api = BackendApiClient("https://app.example", "s" * 32, 10, client=client)
        result = await api.record_transaction(
            91,
            "expense",
            "12.50",
            "Food",
            "Lunch",
            "2026-12-11",
            "4bd846bb-0d8e-4e31-b020-f68dfd89abc1",
        )

        request = requests[0]
        body_hash = hashlib.sha256(request.content).hexdigest()
        timestamp = request.headers["x-bot-timestamp"]
        nonce = request.headers["x-bot-nonce"]
        assert uuid.UUID(nonce)
        canonical = (
            f"{timestamp}\n{nonce}\nPOST\n{request.url.path}\n{body_hash}"
        ).encode()
        expected = hmac.new(b"s" * 32, canonical, hashlib.sha256).hexdigest()
        assert hmac.compare_digest(request.headers["x-bot-signature"], expected)
        assert json.loads(request.content)["draft_id"] == (
            "4bd846bb-0d8e-4e31-b020-f68dfd89abc1"
        )
        assert result["transaction_id"] == transaction_id

    asyncio.run(run_test())


def test_transaction_success_envelope_without_record_id_is_rejected() -> None:
    async def run_test() -> None:
        client = httpx.AsyncClient(
            transport=httpx.MockTransport(
                lambda _request: httpx.Response(
                    201,
                    json={
                        "success": True,
                        "data": {
                            "currency_code": "BDT",
                            "amount_minor": 1250,
                            "duplicate": False,
                        },
                    },
                )
            )
        )
        api = BackendApiClient("https://app.example", "s" * 32, 10, client=client)

        with pytest.raises(BackendApiError, match="could not confirm transaction persistence"):
            await api.record_transaction(
                91,
                "expense",
                "12.50",
                "Food",
                "Lunch",
                "2026-12-11",
                "4bd846bb-0d8e-4e31-b020-f68dfd89abc1",
            )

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


def test_manual_link_command_is_not_exposed_and_settings_uses_same_email_login() -> None:
    async def run_test() -> None:
        assert all(command.command != "link" for command in health.BOT_COMMANDS)
        assert not hasattr(health, "link")
        message = _message()

        await health.settings(message)

        response = message.answer.await_args.args[0]
        assert "/login" in response
        assert "same email address" in response
        assert "pairing code" not in response.lower()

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


def test_invalid_pairing_token_retries_once_with_fresh_token() -> None:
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
                side_effect=[
                    {"token": "a" * 64},
                    {"token": "b" * 64},
                ]
            ),
            pair=AsyncMock(
                side_effect=[
                    BackendApiError(
                        "Pairing token is invalid, expired, or already used",
                        status_code=409,
                    ),
                    {"linked": True, "user_id": "user-id"},
                ]
            ),
        )
        message = _message("12345678")

        await receive_otp(message, state, auth, api)

        assert await state.get_state() is None
        assert api.issue_pairing_token.await_count == 2
        assert api.pair.await_count == 2
        assert api.pair.await_args_list[0].args[0] == "a" * 64
        assert api.pair.await_args_list[1].args[0] == "b" * 64
        assert "successfully verified and linked" in message.answer.await_args.args[0]

    asyncio.run(run_test())


def test_transient_pairing_rpc_failure_retries_without_requesting_another_otp() -> None:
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
                side_effect=[
                    {"token": "a" * 64},
                    {"token": "b" * 64},
                ]
            ),
            pair=AsyncMock(
                side_effect=[
                    BackendApiError(
                        "Telegram account linking could not be completed",
                        status_code=500,
                    ),
                    {"linked": True, "user_id": "user-id"},
                ]
            ),
        )
        message = _message("12345678")

        await receive_otp(message, state, auth, api)

        auth.verify_otp.assert_awaited_once_with("user@example.com", "12345678")
        assert api.issue_pairing_token.await_count == 2
        assert api.pair.await_count == 2
        assert await state.get_state() is None
        assert "successfully verified and linked" in message.answer.await_args.args[0]

    asyncio.run(run_test())


def test_pairing_response_for_different_supabase_identity_fails_closed() -> None:
    async def run_test() -> None:
        state = await _state(
            AuthFlow.otp,
            {"email": "user@example.com", "attempts": 0},
        )
        auth = SimpleNamespace(
            verify_otp=AsyncMock(
                return_value=SupabaseIdentity(
                    user_id="expected-user-id",
                    access_token="access-token",
                )
            ),
            ensure_profile=AsyncMock(),
        )
        api = SimpleNamespace(
            issue_pairing_token=AsyncMock(return_value={"token": "a" * 64}),
            pair=AsyncMock(
                return_value={"linked": True, "user_id": "different-user-id"}
            ),
        )
        message = _message("12345678")

        await receive_otp(message, state, auth, api)

        assert await state.get_state() is None
        assert "could not be linked safely" in message.answer.await_args.args[0]
        assert "successfully verified and linked" not in message.answer.await_args.args[0]

    asyncio.run(run_test())


def test_pairing_rpc_failure_does_not_report_link_success() -> None:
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
                    "Telegram account linking could not be completed",
                    status_code=500,
                )
            ),
        )
        message = _message("12345678")

        await receive_otp(message, state, auth, api)

        assert await state.get_state() is None
        assert "successfully verified and linked" not in message.answer.await_args.args[0]
        assert "request a fresh code" in message.answer.await_args.args[0]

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
