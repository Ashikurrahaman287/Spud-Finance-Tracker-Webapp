import asyncio
import logging
import time
from datetime import date
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock, patch

from aiogram.exceptions import TelegramNetworkError
from aiogram.fsm.context import FSMContext
from aiogram.fsm.storage.base import StorageKey
from aiogram.fsm.storage.memory import MemoryStorage
from aiogram.methods import SetMyCommands
import pytest

from finance_tracker_bot.routers.health import (
    TransactionFlow,
    _format_money,
    _parse_transaction_amount,
    _parse_transaction_date,
    cancel_transaction_confirmation,
    confirm_transaction,
    income,
    transaction_amount,
    transaction_category,
    transaction_date,
    transaction_description,
)
from finance_tracker_bot.services.api_client import BackendApiError
from finance_tracker_bot.__main__ import (
    create_dispatcher,
    register_bot_commands,
    start_polling_with_retry,
)


def test_parse_transaction_amount() -> None:
    assert _parse_transaction_amount("250") == "250"
    assert _parse_transaction_amount("12.50") == "12.50"


@pytest.mark.parametrize("value", ["0", "-25", "0.00", "250.1234", "NaN", "abc"])
def test_parse_transaction_amount_rejects_invalid_values(value: str) -> None:
    assert _parse_transaction_amount(value) is None


def test_parse_transaction_date_rejects_invalid_dates() -> None:
    assert _parse_transaction_date("2026-02-30") is None
    assert _parse_transaction_date("11/12/2026") is None
    assert _parse_transaction_date("2026-12-11") == date(2026, 12, 11)


async def _transaction_state(transaction_type: str = "income") -> FSMContext:
    state = FSMContext(
        storage=MemoryStorage(),
        key=StorageKey(bot_id=1, chat_id=2, user_id=3),
    )
    await state.set_data(
        {
            "transaction_type": transaction_type,
            "amount": "250.00",
            "category": "Food" if transaction_type == "expense" else "Salary",
            "description": "Lunch",
            "transaction_date": "2026-12-11",
            "currency_code": "BDT",
            "draft_id": "4bd846bb-0d8e-4e31-b020-f68dfd89abc1",
            "created_at": time.time(),
        }
    )
    await state.set_state(TransactionFlow.confirmation)
    return state


@pytest.mark.parametrize(("transaction_type", "category"), [("income", "Salary"), ("expense", "Food")])
def test_confirm_successful_income_and_expense(transaction_type: str, category: str) -> None:
    async def run_test() -> None:
        state = await _transaction_state(transaction_type)
        await state.update_data(categories=[category])
        await state.set_state(TransactionFlow.amount)
        amount_message = SimpleNamespace(text="250.00", answer=AsyncMock())
        await transaction_amount(amount_message, state)

        category_callback = SimpleNamespace(
            data="tx:category:0", message=None, answer=AsyncMock()
        )
        await transaction_category(category_callback, state)

        description_message = SimpleNamespace(text="Lunch", answer=AsyncMock())
        await transaction_description(description_message, state)

        date_message = SimpleNamespace(text="2026-12-11", answer=AsyncMock())
        await transaction_date(date_message, state)

        api = SimpleNamespace(
            record_transaction=AsyncMock(
                return_value={
                    "transaction_id": "25000000-0000-4000-8000-000000000001",
                    "currency_code": "BDT",
                    "amount_minor": 25000,
                    "duplicate": False,
                }
            )
        )
        callback = SimpleNamespace(
            from_user=SimpleNamespace(id=91),
            message=None,
            answer=AsyncMock(),
        )

        await confirm_transaction(callback, state, api)

        api.record_transaction.assert_awaited_once_with(
            91,
            transaction_type,
            "250.00",
            category,
            "Lunch",
            "2026-12-11",
            "4bd846bb-0d8e-4e31-b020-f68dfd89abc1",
        )
        assert await state.get_state() is None
        callback.answer.assert_awaited_once_with("Saved")

    asyncio.run(run_test())


def test_duplicate_confirmation_submits_only_once() -> None:
    async def run_test() -> None:
        state = await _transaction_state()
        api = SimpleNamespace(
            record_transaction=AsyncMock(
                return_value={
                    "transaction_id": "25000000-0000-4000-8000-000000000001",
                    "currency_code": "BDT",
                    "amount_minor": 25000,
                    "duplicate": False,
                }
            )
        )
        callback = SimpleNamespace(
            from_user=SimpleNamespace(id=91), message=None, answer=AsyncMock()
        )

        await confirm_transaction(callback, state, api)
        await confirm_transaction(callback, state, api)

        api.record_transaction.assert_awaited_once()

    asyncio.run(run_test())


def test_missing_persistence_confirmation_keeps_draft_without_success_message() -> None:
    async def run_test() -> None:
        state = await _transaction_state()
        api = SimpleNamespace(
            record_transaction=AsyncMock(
                return_value={
                    "currency_code": "BDT",
                    "amount_minor": 25000,
                    "duplicate": False,
                }
            )
        )
        callback = SimpleNamespace(
            from_user=SimpleNamespace(id=91),
            message=None,
            answer=AsyncMock(),
        )

        await confirm_transaction(callback, state, api)

        assert await state.get_state() == TransactionFlow.confirmation
        callback.answer.assert_awaited_once_with(
            "Could not confirm the save",
            show_alert=True,
        )

    asyncio.run(run_test())


def test_cancelled_transaction_is_not_submitted() -> None:
    async def run_test() -> None:
        state = await _transaction_state()
        api = SimpleNamespace(record_transaction=AsyncMock())
        callback = SimpleNamespace(message=None, answer=AsyncMock())

        await cancel_transaction_confirmation(callback, state)

        api.record_transaction.assert_not_awaited()
        assert await state.get_state() is None

    asyncio.run(run_test())


def test_invalid_category_callback_does_not_advance_flow() -> None:
    async def run_test() -> None:
        state = await _transaction_state()
        await state.update_data(categories=["Food"])
        await state.set_state(TransactionFlow.category)
        callback = SimpleNamespace(data="tx:category:8", answer=AsyncMock())

        await transaction_category(callback, state)

        assert await state.get_state() == TransactionFlow.category

    asyncio.run(run_test())


def test_unlinked_user_cannot_start_a_transaction() -> None:
    async def run_test() -> None:
        state = await _transaction_state()
        api = SimpleNamespace(categories=AsyncMock())
        message = SimpleNamespace(
            chat=SimpleNamespace(type="private"), from_user=None, answer=AsyncMock()
        )

        await income(message, state, api)

        api.categories.assert_not_awaited()

    asyncio.run(run_test())


def test_backend_error_keeps_draft_for_retry() -> None:
    async def run_test() -> None:
        state = await _transaction_state()
        api = SimpleNamespace(record_transaction=AsyncMock(side_effect=BackendApiError("Backend error")))
        callback = SimpleNamespace(
            from_user=SimpleNamespace(id=91), message=None, answer=AsyncMock()
        )

        await confirm_transaction(callback, state, api)

        assert await state.get_state() == TransactionFlow.confirmation
        callback.answer.assert_awaited_once_with(
            "Could not save this transaction",
            show_alert=True,
        )

    asyncio.run(run_test())


def test_interrupted_expired_draft_is_cleared_without_saving() -> None:
    async def run_test() -> None:
        state = await _transaction_state()
        await state.set_state(TransactionFlow.amount)
        await state.update_data(created_at=time.time() - 1300)
        message = SimpleNamespace(text="100", answer=AsyncMock())

        await transaction_amount(message, state)

        assert await state.get_state() is None

    asyncio.run(run_test())


def test_format_money_uses_currency_minor_units() -> None:
    assert _format_money(25000, "BDT") == "BDT 250.00"
    assert _format_money(250, "JPY") == "JPY 250"
    assert _format_money(1250, "KWD") == "KWD 1.250"


def test_dispatcher_injects_backend_api_into_handlers() -> None:
    api = object()
    dispatcher = create_dispatcher(api)

    assert dispatcher.workflow_data["api"] is api


def test_command_registration_network_error_does_not_block_polling_startup() -> None:
    bot = AsyncMock()
    bot.set_my_commands.side_effect = TelegramNetworkError(
        method=SetMyCommands(commands=[]),
        message="Telegram is unreachable",
    )

    asyncio.run(register_bot_commands(bot, logging.getLogger(__name__)))

    bot.set_my_commands.assert_awaited_once()


def test_polling_retries_after_telegram_network_error() -> None:
    dispatcher = AsyncMock()
    dispatcher.resolve_used_update_types = Mock(return_value=["message"])
    dispatcher.start_polling.side_effect = [
        TelegramNetworkError(
            method=SetMyCommands(commands=[]),
            message="Telegram is unreachable",
        ),
        None,
    ]

    async def run_test() -> None:
        with patch("finance_tracker_bot.__main__.asyncio.sleep", new=AsyncMock()) as sleep:
            await start_polling_with_retry(
                dispatcher,
                AsyncMock(),
                logging.getLogger(__name__),
            )
        sleep.assert_awaited_once_with(5)

    asyncio.run(run_test())
    assert dispatcher.start_polling.await_count == 2
