import asyncio
import time
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from aiogram.fsm.context import FSMContext
from aiogram.fsm.storage.base import StorageKey
from aiogram.fsm.storage.memory import MemoryStorage

from finance_tracker_bot.routers.debt_credit import (
    DebtCreditFlow,
    _format_detail,
    _to_minor_amount,
    cancel_obligation_draft,
    confirm_creation,
    confirm_settlement,
    enter_description,
    enter_due_date,
    enter_fees_amount,
    enter_interest_amount,
    enter_opened_date,
    enter_person_name,
    enter_principal,
    enter_settlement_date,
    enter_settlement_principal,
    list_all_obligations,
    show_detail,
    show_history,
    skip_description,
)


async def _state(initial: dict[str, object], current: object) -> FSMContext:
    state = FSMContext(
        storage=MemoryStorage(),
        key=StorageKey(bot_id=10, chat_id=20, user_id=30),
    )
    await state.set_data({"created_at": time.time(), **initial})
    await state.set_state(current)
    return state


def _message(text: str) -> SimpleNamespace:
    return SimpleNamespace(text=text, answer=AsyncMock())


def _callback(**values: object) -> SimpleNamespace:
    return SimpleNamespace(message=None, answer=AsyncMock(), **values)


@pytest.mark.parametrize("record_type", ["debt", "credit"])
def test_create_debt_or_credit_through_confirmation(record_type: str) -> None:
    async def run_test() -> None:
        state = await _state(
            {
                "record_type": record_type,
                "currency_code": "BDT",
                "timezone": "Asia/Dhaka",
                "draft_id": "4bd846bb-0d8e-4e31-b020-f68dfd89abc1",
            },
            DebtCreditFlow.person_name,
        )
        await enter_person_name(_message("Asha"), state)
        await enter_principal(_message("125.00"), state)
        await enter_description(_message("Family support"), state)
        await enter_opened_date(_message("2026-12-10"), state)
        await enter_due_date(_message("2026-12-20"), state)

        api = SimpleNamespace(
            debt_credit=AsyncMock(
                return_value={"balance_minor": 12500, "currency_code": "BDT"}
            )
        )
        callback = _callback(from_user=SimpleNamespace(id=9001))
        await confirm_creation(callback, state, api)

        api.debt_credit.assert_awaited_once_with(
            9001,
            "create",
            record_type,
            person_name="Asha",
            amount="125.00",
            description="Family support",
            opened_on="2026-12-10",
            due_on="2026-12-20",
            draft_id="4bd846bb-0d8e-4e31-b020-f68dfd89abc1",
        )
        assert await state.get_state() is None

    asyncio.run(run_test())


@pytest.mark.parametrize(
    "record_type",
    ["debt", "credit"],
)
def test_partial_repayment_or_collection_keeps_interest_and_fees_separate(record_type: str) -> None:
    async def run_test() -> None:
        state = await _state(
            {
                "record_type": record_type,
                "obligation_id": "b8b320c4-402c-4c1a-8f37-5e8a4a3999a2",
                "record": {
                    "id": "b8b320c4-402c-4c1a-8f37-5e8a4a3999a2",
                    "record_type": record_type,
                    "person_name": "Asha",
                    "original_principal_minor": 5000,
                    "balance_minor": 5000,
                    "currency_code": "BDT",
                    "opened_on": "2026-12-01",
                },
                "currency_code": "BDT",
                "timezone": "Asia/Dhaka",
                "remaining_minor": 5000,
                "draft_id": "4bd846bb-0d8e-4e31-b020-f68dfd89abc1",
            },
            DebtCreditFlow.settlement_principal,
        )
        await enter_settlement_principal(_message("20"), state)
        await enter_interest_amount(_message("1.25"), state)
        await enter_fees_amount(_message("0.50"), state)
        await enter_settlement_date(_message("2026-12-11"), state)

        api = SimpleNamespace(
            debt_credit=AsyncMock(
                return_value={
                    "principal_minor": 2000,
                    "interest_minor": 125,
                    "fees_minor": 50,
                    "balance_minor": 3000,
                    "currency_code": "BDT",
                    "status": "partially_settled",
                    "duplicate": False,
                }
            )
        )
        callback = _callback(from_user=SimpleNamespace(id=9001))
        await confirm_settlement(callback, state, api)

        api.debt_credit.assert_awaited_once_with(
            9001,
            "settle",
            record_type,
            obligation_id="b8b320c4-402c-4c1a-8f37-5e8a4a3999a2",
            principal_amount="20",
            interest_amount="1.25",
            fees_amount="0.50",
            event_date="2026-12-11",
            draft_id="4bd846bb-0d8e-4e31-b020-f68dfd89abc1",
        )
        assert await state.get_state() is None

    asyncio.run(run_test())


@pytest.mark.parametrize("record_type", ["debt", "credit"])
def test_full_settlement_uses_current_balance_and_duplicate_callback_is_ignored(record_type: str) -> None:
    async def run_test() -> None:
        state = await _state(
            {
                "record_type": record_type,
                "obligation_id": "b8b320c4-402c-4c1a-8f37-5e8a4a3999a2",
                "principal_amount": "50",
                "interest_amount": "0",
                "fees_amount": "0",
                "event_date": "2026-12-11",
                "currency_code": "BDT",
                "remaining_minor": 5000,
                "draft_id": "4bd846bb-0d8e-4e31-b020-f68dfd89abc1",
            },
            DebtCreditFlow.settlement_confirmation,
        )
        api = SimpleNamespace(
            debt_credit=AsyncMock(
                return_value={
                    "principal_minor": 5000,
                    "balance_minor": 0,
                    "currency_code": "BDT",
                    "status": "settled",
                    "duplicate": False,
                }
            )
        )
        callback = _callback(from_user=SimpleNamespace(id=9001))

        await confirm_settlement(callback, state, api)
        await confirm_settlement(callback, state, api)

        api.debt_credit.assert_awaited_once()

    asyncio.run(run_test())


def test_invalid_amount_cannot_exceed_balance_or_currency_precision() -> None:
    async def run_test() -> None:
        state = await _state(
            {"currency_code": "JPY", "remaining_minor": 250},
            DebtCreditFlow.settlement_principal,
        )

        await enter_settlement_principal(_message("0"), state)
        await enter_settlement_principal(_message("251"), state)
        await enter_settlement_principal(_message("12.5"), state)

        assert await state.get_state() == DebtCreditFlow.settlement_principal

    asyncio.run(run_test())


def test_cancelled_operation_is_cleared_without_backend_write() -> None:
    async def run_test() -> None:
        state = await _state({"record_type": "debt"}, DebtCreditFlow.create_confirmation)
        api = SimpleNamespace(debt_credit=AsyncMock())
        callback = _callback()

        await cancel_obligation_draft(callback, state)

        api.debt_credit.assert_not_awaited()
        assert await state.get_state() is None

    asyncio.run(run_test())


def test_expired_draft_is_rejected() -> None:
    async def run_test() -> None:
        state = await _state({"created_at": time.time() - 1300}, DebtCreditFlow.person_name)

        await enter_person_name(_message("Asha"), state)

        assert await state.get_state() is None

    asyncio.run(run_test())


def test_exact_currency_minor_units_and_detail_summary() -> None:
    assert _to_minor_amount("10.25", "BDT") == 1025
    assert _to_minor_amount("10.25", "JPY") is None
    assert _to_minor_amount("10.250", "KWD") == 10250
    assert _format_detail(
        {
            "record_type": "debt",
            "person_name": "Asha",
            "currency_code": "BDT",
            "original_principal_minor": 5000,
            "balance_minor": 2000,
            "status": "partially_settled",
            "opened_on": "2026-12-01",
            "due_on": None,
            "description": "Medical bill",
        }
    ) == (
        "Debt details\n\nPerson: Asha\nOriginal principal: BDT 50.00\n"
        "Outstanding balance: BDT 20.00\nDescription: Medical bill\n"
        "Date: 2026-12-01\nDue date: None\nStatus: Partially Settled"
    )


def test_settled_records_can_be_opened_and_history_loaded() -> None:
    async def run_test() -> None:
        record_id = "b8b320c4-402c-4c1a-8f37-5e8a4a3999a2"
        record = {
            "id": record_id,
            "record_type": "debt",
            "person_name": "Asha",
            "original_principal_minor": 5000,
            "balance_minor": 0,
            "currency_code": "BDT",
            "opened_on": "2026-12-01",
            "due_on": None,
            "status": "settled",
            "description": "",
        }
        api = SimpleNamespace(
            debt_credit=AsyncMock(
                side_effect=[
                    {"records": [record], "currency_code": "BDT", "timezone": "UTC"},
                    {"record": record, "events": []},
                    {"record": record, "events": []},
                ]
            )
        )
        state = await _state({}, None)
        callback = _callback(
            data="ob:past:debt",
            from_user=SimpleNamespace(id=9001),
        )
        await list_all_obligations(callback, state, api)
        assert api.debt_credit.await_args_list[0].args == (9001, "past", "debt")

        callback.data = f"ob:detail:debt:{record_id}:past"
        await show_detail(callback, api)
        assert api.debt_credit.await_args_list[1].args == (9001, "detail", "debt")

        callback.data = f"ob:history:debt:{record_id}:past"
        await show_history(callback, api)
        assert api.debt_credit.await_args_list[2].args == (9001, "history", "debt")

    asyncio.run(run_test())