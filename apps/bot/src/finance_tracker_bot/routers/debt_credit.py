import time
from datetime import date
from decimal import Decimal, InvalidOperation
from uuid import uuid4

from aiogram import F, Router
from aiogram.filters import Command
from aiogram.fsm.context import FSMContext
from aiogram.fsm.state import State, StatesGroup
from aiogram.types import CallbackQuery, InlineKeyboardButton, InlineKeyboardMarkup, Message

from ..services.api_client import BackendApiClient, BackendApiError
from .health import (
    _format_money,
    _is_expired,
    _minor_units,
    _parse_transaction_amount,
    _parse_transaction_date,
    _require_private,
    _today,
)

router = Router(name="debt_credit")


class DebtCreditFlow(StatesGroup):
    person_name = State()
    principal = State()
    description = State()
    opened_on = State()
    due_on = State()
    create_confirmation = State()
    settlement_principal = State()
    settlement_interest = State()
    settlement_fees = State()
    settlement_date = State()
    settlement_confirmation = State()


def _kind_label(record_type: str) -> str:
    return "Debt" if record_type == "debt" else "Credit"


def _status_label(status: str) -> str:
    return {
        "outstanding": "Outstanding",
        "partially_settled": "Partially Settled",
        "settled": "Settled",
    }.get(status, "Unknown")


def _to_minor_amount(amount: str, currency: str) -> int | None:
    try:
        scaled = Decimal(amount) * (10**_minor_units(currency))
    except (InvalidOperation, ValueError):
        return None
    if not scaled.is_finite() or scaled != scaled.to_integral_value():
        return None
    return int(scaled)


def _menu_keyboard(record_type: str) -> InlineKeyboardMarkup:
    verb = "borrowed" if record_type == "debt" else "lent"
    return InlineKeyboardMarkup(
        inline_keyboard=[
            [InlineKeyboardButton(text=f"Record money {verb}", callback_data=f"ob:record:{record_type}")],
            [InlineKeyboardButton(text=f"Outstanding {_kind_label(record_type).lower()}s", callback_data=f"ob:list:{record_type}")],
            [InlineKeyboardButton(text="All records and history", callback_data=f"ob:past:{record_type}")],
        ]
    )


def _cancel_keyboard() -> InlineKeyboardMarkup:
    return InlineKeyboardMarkup(
        inline_keyboard=[[InlineKeyboardButton(text="Cancel", callback_data="ob:cancel")]]
    )


def _date_keyboard(kind: str) -> InlineKeyboardMarkup:
    rows = [[InlineKeyboardButton(text="Today", callback_data=f"ob:today:{kind}")]]
    if kind == "due":
        rows.append([InlineKeyboardButton(text="No due date", callback_data="ob:no-due")])
    rows.append([InlineKeyboardButton(text="Cancel", callback_data="ob:cancel")])
    return InlineKeyboardMarkup(inline_keyboard=rows)


def _confirmation_keyboard(action: str) -> InlineKeyboardMarkup:
    return InlineKeyboardMarkup(
        inline_keyboard=[
            [
                InlineKeyboardButton(text="Confirm", callback_data=f"ob:confirm:{action}"),
                InlineKeyboardButton(text="Cancel", callback_data="ob:cancel"),
            ]
        ]
    )


def _skip_keyboard(action: str) -> InlineKeyboardMarkup:
    return InlineKeyboardMarkup(
        inline_keyboard=[
            [InlineKeyboardButton(text="Skip", callback_data=f"ob:skip:{action}")],
            [InlineKeyboardButton(text="Cancel", callback_data="ob:cancel")],
        ]
    )


async def _load_menu_data(
    telegram_user_id: int,
    record_type: str,
    api: BackendApiClient,
) -> dict[str, object]:
    result = await api.debt_credit(telegram_user_id, "list", record_type)
    currency = result.get("currency_code")
    timezone = result.get("timezone", "UTC")
    records = result.get("records")
    if not isinstance(currency, str) or not isinstance(records, list):
        raise BackendApiError("Debt and credit records could not be loaded.")
    return {
        "record_type": record_type,
        "currency_code": currency,
        "timezone": timezone if isinstance(timezone, str) else "UTC",
        "records": records,
    }


async def _show_menu(
    message: Message,
    state: FSMContext,
    api: BackendApiClient,
    record_type: str,
) -> None:
    if not await _require_private(message):
        return
    await state.clear()
    try:
        data = await _load_menu_data(message.from_user.id, record_type, api)
    except BackendApiError as error:
        await message.answer(str(error))
        return
    await state.update_data(**data)
    if record_type == "debt":
        prompt = "Debt management: record money you borrowed or view outstanding debts."
    else:
        prompt = "Credit management: record money you lent or view outstanding credits."
    await message.answer(prompt, reply_markup=_menu_keyboard(record_type))


@router.message(Command("debt", ignore_case=True))
async def debt_command(message: Message, state: FSMContext, api: BackendApiClient) -> None:
    await _show_menu(message, state, api, "debt")


@router.message(Command("credit", ignore_case=True))
async def credit_command(message: Message, state: FSMContext, api: BackendApiClient) -> None:
    await _show_menu(message, state, api, "credit")


@router.message(Command("cancel", ignore_case=True))
async def cancel_operation(message: Message, state: FSMContext) -> None:
    if not await _require_private(message):
        return
    if await state.get_state() is None:
        await message.answer("There is no active operation to cancel.")
        return
    await state.clear()
    await message.answer("Operation cancelled. Nothing was saved.")


async def _answer_callback(callback: CallbackQuery, text: str, markup: InlineKeyboardMarkup | None = None) -> None:
    if isinstance(callback.message, Message):
        await callback.message.edit_text(text, reply_markup=markup)


async def _refresh_list(
    callback: CallbackQuery,
    state: FSMContext,
    api: BackendApiClient,
    record_type: str,
    include_settled: bool = False,
) -> None:
    try:
        result = await api.debt_credit(
            callback.from_user.id,
            "past" if include_settled else "list",
            record_type,
        )
    except BackendApiError as error:
        await callback.answer("Could not load records", show_alert=True)
        if isinstance(callback.message, Message):
            await callback.message.answer(str(error))
        return
    currency = result.get("currency_code")
    timezone = result.get("timezone", "UTC")
    records = result.get("records")
    if not isinstance(currency, str) or not isinstance(records, list):
        await callback.answer("Record list was invalid", show_alert=True)
        return
    await state.clear()
    await state.update_data(
        record_type=record_type,
        currency_code=currency,
        timezone=timezone if isinstance(timezone, str) else "UTC",
        records=records,
    )
    if not records:
        await callback.answer()
        await _answer_callback(
            callback,
            f"No {'debt/credit records' if include_settled else f'outstanding {_kind_label(record_type).lower()}s'}.",
            _menu_keyboard(record_type),
        )
        return
    buttons: list[list[InlineKeyboardButton]] = []
    for record in records[:50]:
        if not isinstance(record, dict):
            continue
        record_id = record.get("id")
        person = record.get("person_name")
        balance = record.get("balance_minor")
        currency = record.get("currency_code")
        status = record.get("status")
        if (
            not isinstance(record_id, str)
            or not isinstance(person, str)
            or not isinstance(balance, int)
            or not isinstance(currency, str)
            or not isinstance(status, str)
        ):
            continue
        suffix = _status_label(status) if status == "settled" else _format_money(balance, currency)
        label = f"{person[:28]} · {suffix}"
        buttons.append(
            [InlineKeyboardButton(
                text=label[:64],
                callback_data=f"ob:detail:{record_type}:{record_id}:{'past' if include_settled else 'list'}",
            )]
        )
    buttons.append(
        [InlineKeyboardButton(text="Back", callback_data=f"ob:menu:{record_type}")]
    )
    await callback.answer()
    await _answer_callback(
        callback,
        f"{'All' if include_settled else 'Outstanding'} {_kind_label(record_type).lower()} records. Select one to view details:",
        InlineKeyboardMarkup(inline_keyboard=buttons),
    )


@router.callback_query(F.data.startswith("ob:list:"))
async def list_obligations(callback: CallbackQuery, state: FSMContext, api: BackendApiClient) -> None:
    record_type = (callback.data or "").rsplit(":", 1)[-1]
    if record_type not in {"debt", "credit"}:
        await callback.answer("Invalid request", show_alert=True)
        return
    await _refresh_list(callback, state, api, record_type)


@router.callback_query(F.data.startswith("ob:past:"))
async def list_all_obligations(callback: CallbackQuery, state: FSMContext, api: BackendApiClient) -> None:
    record_type = (callback.data or "").rsplit(":", 1)[-1]
    if record_type not in {"debt", "credit"}:
        await callback.answer("Invalid request", show_alert=True)
        return
    await _refresh_list(callback, state, api, record_type, include_settled=True)


@router.callback_query(F.data.startswith("ob:menu:"))
async def obligation_menu(callback: CallbackQuery, state: FSMContext, api: BackendApiClient) -> None:
    record_type = (callback.data or "").rsplit(":", 1)[-1]
    if record_type not in {"debt", "credit"}:
        await callback.answer("Invalid request", show_alert=True)
        return
    try:
        data = await _load_menu_data(callback.from_user.id, record_type, api)
    except BackendApiError as error:
        await callback.answer("Could not load records", show_alert=True)
        if isinstance(callback.message, Message):
            await callback.message.answer(str(error))
        return
    await state.clear()
    await state.update_data(**data)
    await callback.answer()
    await _answer_callback(
        callback,
        f"{_kind_label(record_type)} management:",
        _menu_keyboard(record_type),
    )


@router.callback_query(F.data.startswith("ob:record:"))
async def begin_record(callback: CallbackQuery, state: FSMContext) -> None:
    record_type = (callback.data or "").rsplit(":", 1)[-1]
    if record_type not in {"debt", "credit"}:
        await callback.answer("Invalid request", show_alert=True)
        return
    data = await state.get_data()
    if data.get("record_type") != record_type or not isinstance(data.get("currency_code"), str):
        await callback.answer("Start again with /debt or /credit", show_alert=True)
        return
    draft_data = {
        **data,
        "draft_id": str(uuid4()),
        "created_at": time.time(),
        "record_type": record_type,
    }
    await state.clear()
    await state.update_data(**draft_data)
    await state.set_state(DebtCreditFlow.person_name)
    await callback.answer()
    if isinstance(callback.message, Message):
        await callback.message.answer("Who did you borrow from?" if record_type == "debt" else "Who did you lend money to?", reply_markup=_cancel_keyboard())


async def _require_active_draft(message: Message, state: FSMContext) -> dict[str, object] | None:
    data = await state.get_data()
    if _is_expired(data):
        await state.clear()
        await message.answer("This draft expired. Start again with /debt or /credit.")
        return None
    return data


async def _require_active_callback(callback: CallbackQuery, state: FSMContext) -> dict[str, object] | None:
    data = await state.get_data()
    if _is_expired(data):
        await state.clear()
        await callback.answer("This draft expired. Start again with /debt or /credit.", show_alert=True)
        return None
    return data


@router.message(DebtCreditFlow.person_name, F.text)
async def enter_person_name(message: Message, state: FSMContext) -> None:
    if not await _require_active_draft(message, state):
        return
    person_name = (message.text or "").strip()
    if not person_name or len(person_name) > 120:
        await message.answer("Enter a name between 1 and 120 characters.", reply_markup=_cancel_keyboard())
        return
    await state.update_data(person_name=person_name)
    await state.set_state(DebtCreditFlow.principal)
    await message.answer("What is the principal amount? Enter a positive number.", reply_markup=_cancel_keyboard())


@router.message(DebtCreditFlow.principal, F.text)
async def enter_principal(message: Message, state: FSMContext) -> None:
    data = await _require_active_draft(message, state)
    if data is None:
        return
    amount = _parse_transaction_amount(message.text or "")
    currency = data.get("currency_code")
    if amount is None or not isinstance(currency, str) or _to_minor_amount(amount, currency) is None:
        await message.answer("Enter a positive amount using the precision supported by your currency.", reply_markup=_cancel_keyboard())
        return
    await state.update_data(principal_amount=amount)
    await state.set_state(DebtCreditFlow.description)
    await message.answer("Add an optional description, or press Skip.", reply_markup=_skip_keyboard("description"))


async def _ask_opening_date(message: Message, state: FSMContext) -> None:
    await state.set_state(DebtCreditFlow.opened_on)
    await message.answer("When did this happen? Send YYYY-MM-DD or press Today.", reply_markup=_date_keyboard("open"))


@router.message(DebtCreditFlow.description, F.text)
async def enter_description(message: Message, state: FSMContext) -> None:
    data = await _require_active_draft(message, state)
    if data is None:
        return
    description = (message.text or "").strip()
    if len(description) > 500:
        await message.answer("Keep the description under 500 characters, or press Skip.", reply_markup=_skip_keyboard("description"))
        return
    await state.update_data(description=description)
    await _ask_opening_date(message, state)


@router.callback_query(DebtCreditFlow.description, F.data == "ob:skip:description")
async def skip_description(callback: CallbackQuery, state: FSMContext) -> None:
    if await _require_active_callback(callback, state) is None:
        return
    await state.update_data(description="")
    await state.set_state(DebtCreditFlow.opened_on)
    await callback.answer()
    if isinstance(callback.message, Message):
        await callback.message.answer("When did this happen? Send YYYY-MM-DD or press Today.", reply_markup=_date_keyboard("open"))


async def _parse_date_from_message(message: Message, state: FSMContext) -> date | None:
    data = await _require_active_draft(message, state)
    if data is None:
        return None
    timezone = data.get("timezone", "UTC")
    parsed = _parse_transaction_date(message.text or "", str(timezone))
    if parsed is None:
        await message.answer("That date is invalid. Use YYYY-MM-DD, for example 2026-12-11.", reply_markup=_cancel_keyboard())
    return parsed


@router.message(DebtCreditFlow.opened_on, F.text)
async def enter_opened_date(message: Message, state: FSMContext) -> None:
    parsed = await _parse_date_from_message(message, state)
    if parsed is None:
        return
    if parsed > _today(str((await state.get_data()).get("timezone", "UTC"))):
        await message.answer("The borrowing or lending date cannot be in the future.", reply_markup=_date_keyboard("open"))
        return
    await state.update_data(opened_on=parsed.isoformat())
    await state.set_state(DebtCreditFlow.due_on)
    await message.answer("Add an optional due date, or choose No due date.", reply_markup=_date_keyboard("due"))


async def _confirm_creation(message: Message, state: FSMContext, due_on: str | None) -> None:
    data = await state.get_data()
    if _is_expired(data):
        await state.clear()
        await message.answer("This draft expired. Start again with /debt or /credit.")
        return
    await state.update_data(due_on=due_on)
    await state.set_state(DebtCreditFlow.create_confirmation)
    record_type = str(data["record_type"])
    currency = str(data["currency_code"])
    amount = _to_minor_amount(str(data["principal_amount"]), currency)
    if amount is None:
        await state.clear()
        await message.answer("The principal amount is invalid. Start again with /debt or /credit.")
        return
    detail = str(data.get("description", "")) or "(none)"
    due_label = due_on or "None"
    label = "Borrowing" if record_type == "debt" else "Lending"
    await message.answer(
        f"Confirm {label.lower()}:\n\n"
        f"Person: {data['person_name']}\n"
        f"Original principal: {_format_money(amount, currency)}\n"
        f"Description: {detail}\n"
        f"Date: {data['opened_on']}\n"
        f"Due date: {due_label}\n"
        "Status: Outstanding",
        reply_markup=_confirmation_keyboard("create"),
    )


@router.message(DebtCreditFlow.due_on, F.text)
async def enter_due_date(message: Message, state: FSMContext) -> None:
    parsed = await _parse_date_from_message(message, state)
    if parsed is None:
        return
    data = await state.get_data()
    if parsed.isoformat() < str(data.get("opened_on", "")):
        await message.answer("The due date cannot be before the borrowing or lending date.", reply_markup=_date_keyboard("due"))
        return
    await _confirm_creation(message, state, parsed.isoformat())


@router.callback_query(DebtCreditFlow.opened_on, F.data == "ob:today:open")
@router.callback_query(DebtCreditFlow.due_on, F.data == "ob:today:due")
async def choose_today(callback: CallbackQuery, state: FSMContext) -> None:
    data = await _require_active_callback(callback, state)
    if data is None:
        return
    stage = (callback.data or "").rsplit(":", 1)[-1]
    today = _today(str(data.get("timezone", "UTC"))).isoformat()
    await callback.answer()
    if stage == "open":
        await state.update_data(opened_on=today)
        await state.set_state(DebtCreditFlow.due_on)
        if isinstance(callback.message, Message):
            await callback.message.answer("Add an optional due date, or choose No due date.", reply_markup=_date_keyboard("due"))
        return
    opened_on = data.get("opened_on")
    if isinstance(opened_on, str) and today < opened_on:
        if isinstance(callback.message, Message):
            await callback.message.answer("The due date cannot be before the borrowing or lending date.", reply_markup=_date_keyboard("due"))
        return
    if isinstance(callback.message, Message):
        await _confirm_creation(callback.message, state, today)


@router.callback_query(DebtCreditFlow.due_on, F.data == "ob:no-due")
async def choose_no_due_date(callback: CallbackQuery, state: FSMContext) -> None:
    if await _require_active_callback(callback, state) is None:
        return
    await callback.answer()
    if isinstance(callback.message, Message):
        await _confirm_creation(callback.message, state, None)


async def _load_record(
    callback: CallbackQuery,
    api: BackendApiClient,
    record_type: str,
    obligation_id: str,
    include_history: bool = False,
) -> dict[str, object] | None:
    result = await api.debt_credit(
        callback.from_user.id,
        "history" if include_history else "detail",
        record_type,
        obligation_id=obligation_id,
    )
    record = result.get("record")
    return record if isinstance(record, dict) else None


def _detail_keyboard(
    record_type: str,
    record_id: str,
    outstanding: int,
    include_settled: bool = False,
) -> InlineKeyboardMarkup:
    rows = []
    if outstanding > 0:
        text = "Record repayment" if record_type == "debt" else "Record collection"
        action = "repay" if record_type == "debt" else "collect"
        rows.append([InlineKeyboardButton(text=text, callback_data=f"ob:{action}:{record_id}")])
    rows.append([InlineKeyboardButton(text="View history", callback_data=f"ob:history:{record_type}:{record_id}")])
    list_action = "past" if include_settled else "list"
    rows.append([InlineKeyboardButton(text="Back to list", callback_data=f"ob:{list_action}:{record_type}")])
    return InlineKeyboardMarkup(inline_keyboard=rows)


def _format_detail(record: dict[str, object]) -> str | None:
    person = record.get("person_name")
    currency = record.get("currency_code")
    principal = record.get("original_principal_minor")
    balance = record.get("balance_minor")
    record_type = record.get("record_type")
    status = record.get("status")
    if (
        not isinstance(person, str)
        or not isinstance(currency, str)
        or not isinstance(principal, int)
        or not isinstance(balance, int)
        or not isinstance(record_type, str)
        or not isinstance(status, str)
    ):
        return None
    description = record.get("description") or "(none)"
    due_on = record.get("due_on") or "None"
    opened_on = record.get("opened_on") or ""
    return (
        f"{_kind_label(record_type)} details\n\n"
        f"Person: {person}\n"
        f"Original principal: {_format_money(principal, currency)}\n"
        f"Outstanding balance: {_format_money(balance, currency)}\n"
        f"Description: {description}\n"
        f"Date: {opened_on}\n"
        f"Due date: {due_on}\n"
        f"Status: {_status_label(status)}"
    )


@router.callback_query(F.data.startswith("ob:detail:"))
async def show_detail(callback: CallbackQuery, api: BackendApiClient) -> None:
    parts = (callback.data or "").split(":")
    if (
        len(parts) not in {4, 5}
        or parts[2] not in {"debt", "credit"}
        or (len(parts) == 5 and parts[4] not in {"list", "past"})
    ):
        await callback.answer("Invalid request", show_alert=True)
        return
    include_settled = len(parts) == 5 and parts[4] == "past"
    try:
        record = await _load_record(callback, api, parts[2], parts[3])
    except BackendApiError as error:
        await callback.answer("Could not load details", show_alert=True)
        if isinstance(callback.message, Message):
            await callback.message.answer(str(error))
        return
    if record is None:
        await callback.answer("Record not found", show_alert=True)
        return
    text = _format_detail(record)
    balance = record.get("balance_minor")
    record_id = record.get("id")
    if text is None or not isinstance(balance, int) or not isinstance(record_id, str):
        await callback.answer("Record details are unavailable", show_alert=True)
        return
    await callback.answer()
    await _answer_callback(
        callback,
        text,
        _detail_keyboard(parts[2], record_id, balance, include_settled),
    )


@router.callback_query(F.data.startswith("ob:history:"))
async def show_history(callback: CallbackQuery, api: BackendApiClient) -> None:
    parts = (callback.data or "").split(":")
    if (
        len(parts) not in {4, 5}
        or parts[2] not in {"debt", "credit"}
        or (len(parts) == 5 and parts[4] not in {"list", "past"})
    ):
        await callback.answer("Invalid request", show_alert=True)
        return
    include_settled = len(parts) == 5 and parts[4] == "past"
    try:
        result = await api.debt_credit(
            callback.from_user.id,
            "history",
            parts[2],
            obligation_id=parts[3],
        )
    except BackendApiError as error:
        await callback.answer("Could not load history", show_alert=True)
        if isinstance(callback.message, Message):
            await callback.message.answer(str(error))
        return
    record = result.get("record")
    events = result.get("events")
    if not isinstance(record, dict) or not isinstance(events, list):
        await callback.answer("Record not found", show_alert=True)
        return
    currency = record.get("currency_code")
    if not isinstance(currency, str):
        await callback.answer("History is unavailable", show_alert=True)
        return
    lines = [f"{_kind_label(parts[2])} history for {record.get('person_name', 'contact')}:"]
    for event in events[-20:]:
        if not isinstance(event, dict):
            continue
        event_type = event.get("event_type")
        principal = event.get("principal_minor")
        interest = event.get("interest_minor")
        fees = event.get("fees_minor")
        balance = event.get("balance_after_minor")
        event_date = str(event.get("transaction_date", ""))[:10]
        if not all(isinstance(value, int) for value in (principal, interest, fees, balance)):
            continue
        title = "Opened" if event_type == "opened" else "Repaid" if parts[2] == "debt" else "Collected"
        lines.append(
            f"\n{event_date} · {title}: {_format_money(principal, currency)}"
            f"\nInterest: {_format_money(interest, currency)} · Fees: {_format_money(fees, currency)}"
            f"\nRemaining: {_format_money(balance, currency)}"
        )
    await callback.answer()
    await _answer_callback(
        callback,
        "\n".join(lines)[:4000],
        _detail_keyboard(
            parts[2],
            parts[3],
            int(record.get("balance_minor", 0)),
            include_settled,
        ),
    )


async def _begin_settlement(
    callback: CallbackQuery,
    state: FSMContext,
    api: BackendApiClient,
    record_type: str,
    obligation_id: str,
) -> None:
    try:
        result = await api.debt_credit(
            callback.from_user.id,
            "detail",
            record_type,
            obligation_id=obligation_id,
        )
    except BackendApiError as error:
        await callback.answer("Could not load this record", show_alert=True)
        if isinstance(callback.message, Message):
            await callback.message.answer(str(error))
        return
    record = result.get("record")
    if not isinstance(record, dict):
        await callback.answer("Record not found", show_alert=True)
        return
    balance = record.get("balance_minor")
    currency = record.get("currency_code")
    if not isinstance(balance, int) or balance <= 0 or not isinstance(currency, str):
        await callback.answer("This record is already settled", show_alert=True)
        return
    await state.clear()
    await state.update_data(
        record_type=record_type,
        obligation_id=obligation_id,
        record=record,
        currency_code=currency,
        timezone=result.get("timezone") if isinstance(result.get("timezone"), str) else "UTC",
        remaining_minor=balance,
        draft_id=str(uuid4()),
        created_at=time.time(),
    )
    await state.set_state(DebtCreditFlow.settlement_principal)
    await callback.answer()
    if isinstance(callback.message, Message):
        currency = str(record["currency_code"])
        verb = "repay" if record_type == "debt" else "collect"
        await callback.message.answer(
            f"How much principal will you {verb}? Outstanding: {_format_money(balance, currency)}. Enter a positive amount.",
            reply_markup=_cancel_keyboard(),
        )


@router.callback_query(F.data.startswith("ob:repay:"))
async def begin_repayment(callback: CallbackQuery, state: FSMContext, api: BackendApiClient) -> None:
    await _begin_settlement(callback, state, api, "debt", (callback.data or "").rsplit(":", 1)[-1])


@router.callback_query(F.data.startswith("ob:collect:"))
async def begin_collection(callback: CallbackQuery, state: FSMContext, api: BackendApiClient) -> None:
    await _begin_settlement(callback, state, api, "credit", (callback.data or "").rsplit(":", 1)[-1])


@router.message(DebtCreditFlow.settlement_principal, F.text)
async def enter_settlement_principal(message: Message, state: FSMContext) -> None:
    data = await _require_active_draft(message, state)
    if data is None:
        return
    amount = _parse_transaction_amount(message.text or "")
    currency = data.get("currency_code")
    remaining = data.get("remaining_minor")
    amount_minor = _to_minor_amount(amount, currency) if amount and isinstance(currency, str) else None
    if amount_minor is None or not isinstance(remaining, int) or amount_minor > remaining:
        await message.answer("Enter a positive amount no greater than the outstanding principal.", reply_markup=_cancel_keyboard())
        return
    await state.update_data(principal_amount=amount)
    await state.set_state(DebtCreditFlow.settlement_interest)
    label = "paid" if data.get("record_type") == "debt" else "received"
    await message.answer(
        f"Any interest {label}? Enter an amount or press Skip. Interest is recorded separately from principal.",
        reply_markup=_skip_keyboard("interest"),
    )


async def _set_optional_amount(
    message: Message,
    state: FSMContext,
    field: str,
    next_state: State,
    prompt: str,
    skip_action: str,
) -> None:
    data = await _require_active_draft(message, state)
    if data is None:
        return
    raw = (message.text or "").strip()
    amount = "0" if raw == "0" else _parse_transaction_amount(raw)
    currency = data.get("currency_code")
    if amount is None or not isinstance(currency, str) or _to_minor_amount(amount, currency) is None:
        await message.answer("Enter zero or a positive amount with valid currency precision, or press Skip.", reply_markup=_skip_keyboard(skip_action))
        return
    await state.update_data(**{field: amount})
    await state.set_state(next_state)
    markup = _skip_keyboard("fees") if field == "interest_amount" else _date_keyboard("settle")
    await message.answer(prompt, reply_markup=markup)


@router.message(DebtCreditFlow.settlement_interest, F.text)
async def enter_interest_amount(message: Message, state: FSMContext) -> None:
    data = await state.get_data()
    verb = "paid" if data.get("record_type") == "debt" else "received"
    await _set_optional_amount(
        message,
        state,
        "interest_amount",
        DebtCreditFlow.settlement_fees,
        f"Any fees or other charges {verb}? Enter an amount or press Skip. Fees are recorded separately.",
        "interest",
    )


@router.callback_query(DebtCreditFlow.settlement_interest, F.data == "ob:skip:interest")
async def skip_interest(callback: CallbackQuery, state: FSMContext) -> None:
    data = await _require_active_callback(callback, state)
    if data is None:
        return
    await state.update_data(interest_amount="0")
    await state.set_state(DebtCreditFlow.settlement_fees)
    await callback.answer()
    if isinstance(callback.message, Message):
        verb = "paid" if data.get("record_type") == "debt" else "received"
        await callback.message.answer(f"Any fees or other charges {verb}? Enter an amount or press Skip.", reply_markup=_skip_keyboard("fees"))


@router.message(DebtCreditFlow.settlement_fees, F.text)
async def enter_fees_amount(message: Message, state: FSMContext) -> None:
    await _set_optional_amount(
        message,
        state,
        "fees_amount",
        DebtCreditFlow.settlement_date,
        "When did this payment happen? Send YYYY-MM-DD or press Today.",
        "fees",
    )


@router.callback_query(DebtCreditFlow.settlement_fees, F.data == "ob:skip:fees")
async def skip_fees(callback: CallbackQuery, state: FSMContext) -> None:
    data = await _require_active_callback(callback, state)
    if data is None:
        return
    await state.update_data(fees_amount="0")
    await state.set_state(DebtCreditFlow.settlement_date)
    await callback.answer()
    if isinstance(callback.message, Message):
        await callback.message.answer("When did this payment happen? Send YYYY-MM-DD or press Today.", reply_markup=_date_keyboard("settle"))


async def _confirm_settlement(message: Message, state: FSMContext, event_date: date) -> None:
    data = await state.get_data()
    if _is_expired(data):
        await state.clear()
        await message.answer("This draft expired. Start again with /debt or /credit.")
        return
    await state.update_data(event_date=event_date.isoformat())
    await state.set_state(DebtCreditFlow.settlement_confirmation)
    record = data.get("record")
    if not isinstance(record, dict):
        await state.clear()
        await message.answer("This record is unavailable. Start again from /debt or /credit.")
        return
    record_type = str(data["record_type"])
    currency = str(data["currency_code"])
    principal_minor = _to_minor_amount(str(data["principal_amount"]), currency)
    interest_minor = _to_minor_amount(str(data.get("interest_amount", "0")), currency)
    fees_minor = _to_minor_amount(str(data.get("fees_amount", "0")), currency)
    if principal_minor is None or interest_minor is None or fees_minor is None:
        await state.clear()
        await message.answer("The payment amounts are invalid. Start again with /debt or /credit.")
        return
    principal = record.get("original_principal_minor")
    remaining = data.get("remaining_minor")
    if not isinstance(principal, int) or not isinstance(remaining, int):
        await state.clear()
        await message.answer("The balance is unavailable. Start again from /debt or /credit.")
        return
    new_balance = remaining - principal_minor
    status = "Settled" if new_balance == 0 else "Partially Settled"
    action_label = "Amount repaid" if record_type == "debt" else "Amount collected"
    extra_label = "Interest paid" if record_type == "debt" else "Interest received"
    await message.answer(
        f"Confirm {_kind_label(record_type).lower()} settlement:\n\n"
        f"Person: {record.get('person_name', '')}\n"
        f"Original principal: {_format_money(principal, currency)}\n"
        f"{action_label}: {_format_money(principal_minor, currency)}\n"
        f"{extra_label}: {_format_money(interest_minor, currency)}\n"
        f"Fees/charges: {_format_money(fees_minor, currency)}\n"
        f"Remaining principal: {_format_money(new_balance, currency)}\n"
        f"Date: {event_date.isoformat()}\n"
        f"Status: {status}",
        reply_markup=_confirmation_keyboard("settle"),
    )


@router.message(DebtCreditFlow.settlement_date, F.text)
async def enter_settlement_date(message: Message, state: FSMContext) -> None:
    parsed = await _parse_date_from_message(message, state)
    if parsed is None:
        return
    timezone = str((await state.get_data()).get("timezone", "UTC"))
    if parsed > _today(timezone):
        await message.answer("The payment date cannot be in the future.", reply_markup=_date_keyboard("settle"))
        return
    data = await state.get_data()
    record = data.get("record")
    if isinstance(record, dict) and isinstance(record.get("opened_on"), str) and parsed.isoformat() < record["opened_on"]:
        await message.answer("The payment date cannot be before the opening date.", reply_markup=_date_keyboard("settle"))
        return
    await _confirm_settlement(message, state, parsed)


@router.callback_query(DebtCreditFlow.settlement_date, F.data == "ob:today:settle")
async def choose_settlement_today(callback: CallbackQuery, state: FSMContext) -> None:
    data = await _require_active_callback(callback, state)
    if data is None:
        return
    today = _today(str(data.get("timezone", "UTC")))
    record = data.get("record")
    if isinstance(record, dict) and isinstance(record.get("opened_on"), str) and today.isoformat() < record["opened_on"]:
        await callback.answer("Today is before this record's opening date", show_alert=True)
        return
    await callback.answer()
    if isinstance(callback.message, Message):
        await _confirm_settlement(callback.message, state, today)


@router.callback_query(DebtCreditFlow.create_confirmation, F.data == "ob:confirm:create")
async def confirm_creation(callback: CallbackQuery, state: FSMContext, api: BackendApiClient) -> None:
    data = await _require_active_callback(callback, state)
    if data is None:
        return
    try:
        result = await api.debt_credit(
            callback.from_user.id,
            "create",
            str(data["record_type"]),
            person_name=str(data["person_name"]),
            amount=str(data["principal_amount"]),
            description=str(data.get("description", "")),
            opened_on=str(data["opened_on"]),
            due_on=data.get("due_on"),
            draft_id=str(data["draft_id"]),
        )
    except BackendApiError as error:
        await callback.answer("Could not save this record", show_alert=True)
        if isinstance(callback.message, Message):
            await callback.message.answer(str(error))
        return
    balance = result.get("balance_minor")
    currency = result.get("currency_code")
    if not isinstance(balance, int) or not isinstance(currency, str):
        await callback.answer("The backend response was invalid", show_alert=True)
        return
    label = "Debt" if data.get("record_type") == "debt" else "Credit"
    person = str(data.get("person_name", ""))
    await state.clear()
    await callback.answer("Saved")
    if isinstance(callback.message, Message):
        await callback.message.edit_text(
            f"{label} recorded for {person}.\n"
            f"Original principal: {_format_money(balance, currency)}\n"
            f"Remaining balance: {_format_money(balance, currency)}\n"
            "Status: Outstanding"
        )


@router.callback_query(DebtCreditFlow.settlement_confirmation, F.data == "ob:confirm:settle")
async def confirm_settlement(callback: CallbackQuery, state: FSMContext, api: BackendApiClient) -> None:
    data = await _require_active_callback(callback, state)
    if data is None:
        return
    try:
        result = await api.debt_credit(
            callback.from_user.id,
            "settle",
            str(data["record_type"]),
            obligation_id=str(data["obligation_id"]),
            principal_amount=str(data["principal_amount"]),
            interest_amount=str(data.get("interest_amount", "0")),
            fees_amount=str(data.get("fees_amount", "0")),
            event_date=str(data["event_date"]),
            draft_id=str(data["draft_id"]),
        )
    except BackendApiError as error:
        await callback.answer("Could not save this payment", show_alert=True)
        if isinstance(callback.message, Message):
            await callback.message.answer(str(error))
        return
    balance = result.get("balance_minor")
    currency = result.get("currency_code")
    principal = result.get("principal_minor")
    if not all(isinstance(value, int) for value in (balance, principal)) or not isinstance(currency, str):
        await callback.answer("The backend response was invalid", show_alert=True)
        return
    record_type = str(data["record_type"])
    label = "repaid" if record_type == "debt" else "collected"
    status = result.get("status")
    await state.clear()
    await callback.answer("Saved" if result.get("duplicate") is not True else "Already recorded")
    if isinstance(callback.message, Message):
        await callback.message.edit_text(
            f"{_kind_label(record_type)} payment recorded.\n"
            f"Principal {label}: {_format_money(principal, currency)}\n"
            f"Remaining balance: {_format_money(balance, currency)}\n"
            f"Status: {_status_label(str(status))}"
        )


@router.callback_query(F.data == "ob:cancel")
async def cancel_obligation_draft(callback: CallbackQuery, state: FSMContext) -> None:
    data = await state.get_data()
    record_type = data.get("record_type")
    await state.clear()
    await callback.answer("Cancelled")
    if isinstance(callback.message, Message):
        await callback.message.edit_text(
            "Operation cancelled. Nothing was saved.",
            reply_markup=_menu_keyboard(record_type) if record_type in {"debt", "credit"} else None,
        )