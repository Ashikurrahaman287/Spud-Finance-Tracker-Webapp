import re
import time
from datetime import date, datetime, timezone
from decimal import Decimal, InvalidOperation
from uuid import uuid4
from zoneinfo import ZoneInfo

from aiogram import F, Router
from aiogram.filters import Command
from aiogram.fsm.context import FSMContext
from aiogram.fsm.state import State, StatesGroup
from aiogram.types import BotCommand, CallbackQuery, InlineKeyboardButton, InlineKeyboardMarkup, Message

from ..services.api_client import BackendApiClient, BackendApiError

router = Router(name="finance")


class TransactionFlow(StatesGroup):
    amount = State()
    category = State()
    description = State()
    transaction_date = State()
    confirmation = State()


BOT_COMMANDS = [
    BotCommand(command="start", description="Start the bot"),
    BotCommand(command="login", description="Verify your email with a code"),
    BotCommand(command="resend", description="Resend the email verification code"),
    BotCommand(command="help", description="Show available commands"),
    BotCommand(command="income", description="Record income"),
    BotCommand(command="expense", description="Record an expense"),
    BotCommand(command="debt", description="Manage money you owe"),
    BotCommand(command="credit", description="Manage money owed to you"),
    BotCommand(command="cancel", description="Cancel the current entry"),
    BotCommand(command="today", description="Today's financial report"),
    BotCommand(command="l7", description="Financial report for 7 days"),
    BotCommand(command="l30", description="Financial report for 30 days"),
    BotCommand(command="settings", description="Account setup information"),
]

_AMOUNT_PATTERN = re.compile(r"^\d{1,13}(?:\.\d{1,3})?$")
_ZERO_DECIMAL_CURRENCIES = {
    "BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW",
    "PYG", "RWF", "UGX", "UYI", "VND", "VUV", "XAF", "XOF", "XPF",
}
_THREE_DECIMAL_CURRENCIES = {"BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"}


def _minor_units(currency: str) -> int:
    if currency in _ZERO_DECIMAL_CURRENCIES:
        return 0
    if currency in _THREE_DECIMAL_CURRENCIES:
        return 3
    return 2


def _format_money(amount_minor: int | str, currency: str) -> str:
    digits = _minor_units(currency)
    amount = Decimal(str(amount_minor)) / (10**digits)
    return f"{currency} {amount:,.{digits}f}"


def _is_minor_amount(value: object) -> bool:
    return (
        (isinstance(value, int) and not isinstance(value, bool))
        or (isinstance(value, str) and re.fullmatch(r"-?\d+", value) is not None)
    )


def _expected_minor_amount(value: object, currency: object) -> int | None:
    if not isinstance(value, str) or not isinstance(currency, str):
        return None
    try:
        amount = Decimal(value) * (10**_minor_units(currency))
    except InvalidOperation:
        return None
    if not amount.is_finite() or amount != amount.to_integral_value():
        return None
    return int(amount)


def _parse_transaction_amount(raw: str) -> str | None:
    value = raw.strip()
    if not _AMOUNT_PATTERN.fullmatch(value):
        return None
    try:
        amount = Decimal(value)
    except InvalidOperation:
        return None
    if not amount.is_finite() or amount <= 0:
        return None
    return format(amount, "f")


def _today(timezone_name: str) -> date:
    try:
        zone = ZoneInfo(timezone_name)
    except (ValueError, TypeError):
        zone = ZoneInfo("UTC")
    return datetime.now(timezone.utc).astimezone(zone).date()


def _parse_transaction_date(raw: str, timezone_name: str = "UTC") -> date | None:
    value = raw.strip().lower()
    if value == "today":
        return _today(timezone_name)
    try:
        parsed = date.fromisoformat(value)
    except ValueError:
        return None
    return parsed if parsed.isoformat() == value else None


def _is_expired(data: dict[str, object]) -> bool:
    created_at = data.get("created_at")
    return not isinstance(created_at, (int, float)) or time.time() - created_at > 1200


def _category_keyboard(categories: list[str]) -> InlineKeyboardMarkup:
    return InlineKeyboardMarkup(
        inline_keyboard=[
            [InlineKeyboardButton(text=name, callback_data=f"tx:category:{index}")]
            for index, name in enumerate(categories)
        ]
    )


def _date_keyboard() -> InlineKeyboardMarkup:
    return InlineKeyboardMarkup(
        inline_keyboard=[[InlineKeyboardButton(text="Today", callback_data="tx:today")]]
    )


def _confirmation_keyboard() -> InlineKeyboardMarkup:
    return InlineKeyboardMarkup(
        inline_keyboard=[
            [
                InlineKeyboardButton(text="Confirm", callback_data="tx:confirm"),
                InlineKeyboardButton(text="Cancel", callback_data="tx:cancel"),
            ]
        ]
    )


async def _require_private(message: Message) -> bool:
    if message.chat.type != "private":
        await message.answer("For privacy, use this command in a private chat with the bot.")
        return False
    return message.from_user is not None


@router.message(Command("help", ignore_case=True))
async def help_command(message: Message) -> None:
    command_list = "\n".join(f"/{command.command} - {command.description}" for command in BOT_COMMANDS)
    await message.answer(
        "Spud Finance Tracker commands:\n\n"
        f"{command_list}\n\n"
        "Use /income, /expense, /debt, or /credit to manage your finances. "
        "Review each operation before it is saved. Use /cancel to discard an unfinished entry. "
        "Use /login to verify your email and securely link your existing Spud account. "
        "Do not send payment credentials here."
    )


@router.message(Command("settings", ignore_case=True))
async def settings(message: Message) -> None:
    await message.answer(
        "Manage your profile, preferred currency, and workspace on the Finance Tracker website. "
        "To use the same account here, send /login in this private chat and verify the same email address "
        "you use on the website. Your Telegram account will be connected automatically."
    )


async def _start_transaction(
    message: Message,
    state: FSMContext,
    api: BackendApiClient,
    transaction_type: str,
) -> None:
    if not await _require_private(message):
        return
    await state.clear()
    try:
        result = await api.categories(message.from_user.id, transaction_type)
    except BackendApiError as error:
        await message.answer(str(error))
        return
    categories = result.get("categories")
    currency = result.get("currency_code")
    timezone_name = result.get("timezone", "UTC")
    if (
        not isinstance(categories, list)
        or not categories
        or not all(isinstance(item, str) for item in categories)
        or not isinstance(currency, str)
    ):
        await message.answer("Categories are unavailable. Finish account setup in the web app, then try again.")
        return
    await state.update_data(
        transaction_type=transaction_type,
        categories=categories,
        currency_code=currency,
        timezone=timezone_name if isinstance(timezone_name, str) else "UTC",
        draft_id=str(uuid4()),
        created_at=time.time(),
    )
    await state.set_state(TransactionFlow.amount)
    await message.answer(f"What is the {transaction_type} amount? Send a positive number.")


@router.message(Command("income", ignore_case=True))
async def income(message: Message, state: FSMContext, api: BackendApiClient) -> None:
    await _start_transaction(message, state, api, "income")


@router.message(Command("expense", ignore_case=True))
async def expense(message: Message, state: FSMContext, api: BackendApiClient) -> None:
    await _start_transaction(message, state, api, "expense")


@router.message(Command("cancel", ignore_case=True))
async def cancel_transaction(message: Message, state: FSMContext) -> None:
    if not await _require_private(message):
        return
    if await state.get_state() is None:
        await message.answer("There is no transaction to cancel.")
        return
    await state.clear()
    await message.answer("Operation cancelled. Nothing was saved.")


@router.message(TransactionFlow.amount, F.text)
async def transaction_amount(message: Message, state: FSMContext) -> None:
    data = await state.get_data()
    if _is_expired(data):
        await state.clear()
        await message.answer("This transaction draft expired. Start again with /income or /expense.")
        return
    amount = _parse_transaction_amount(message.text or "")
    if amount is None:
        await message.answer("Enter a positive amount, for example 250 or 12.50.")
        return
    await state.update_data(amount=amount)
    await state.set_state(TransactionFlow.category)
    categories = data.get("categories", [])
    await message.answer("Select a category:", reply_markup=_category_keyboard(categories))


@router.callback_query(TransactionFlow.category, F.data.startswith("tx:category:"))
async def transaction_category(callback: CallbackQuery, state: FSMContext) -> None:
    data = await state.get_data()
    if _is_expired(data):
        await state.clear()
        await callback.answer("This draft expired. Start again with /income or /expense.", show_alert=True)
        return
    categories = data.get("categories", [])
    try:
        index = int((callback.data or "").rsplit(":", 1)[1])
        category = categories[index]
    except (ValueError, IndexError, TypeError):
        await callback.answer("That category is no longer available.", show_alert=True)
        return
    await state.update_data(category=category)
    await state.set_state(TransactionFlow.description)
    await callback.answer()
    if isinstance(callback.message, Message):
        await callback.message.answer(
            "Add a short description, or press Skip.",
            reply_markup=InlineKeyboardMarkup(
                inline_keyboard=[[InlineKeyboardButton(text="Skip", callback_data="tx:skip-description")]]
            ),
        )


@router.message(TransactionFlow.description, F.text)
async def transaction_description(message: Message, state: FSMContext) -> None:
    data = await state.get_data()
    if _is_expired(data):
        await state.clear()
        await message.answer("This transaction draft expired. Start again with /income or /expense.")
        return
    description = (message.text or "").strip()
    if len(description) > 500:
        await message.answer("Keep the description under 500 characters, or press Skip.")
        return
    await state.update_data(description=description)
    await state.set_state(TransactionFlow.transaction_date)
    await message.answer("Send the transaction date as YYYY-MM-DD, or press Today.", reply_markup=_date_keyboard())


@router.callback_query(TransactionFlow.description, F.data == "tx:skip-description")
async def skip_transaction_description(callback: CallbackQuery, state: FSMContext) -> None:
    await state.update_data(description="")
    await state.set_state(TransactionFlow.transaction_date)
    await callback.answer()
    if isinstance(callback.message, Message):
        await callback.message.answer("Send the transaction date as YYYY-MM-DD, or press Today.", reply_markup=_date_keyboard())


async def _show_transaction_confirmation(message: Message, state: FSMContext, transaction_date: date) -> None:
    data = await state.get_data()
    if _is_expired(data):
        await state.clear()
        await message.answer("This transaction draft expired. Start again with /income or /expense.")
        return
    await state.update_data(transaction_date=transaction_date.isoformat())
    await state.set_state(TransactionFlow.confirmation)
    transaction_type = str(data["transaction_type"])
    description = str(data.get("description", "")) or "(none)"
    currency = str(data.get("currency_code", ""))
    summary = (
        f"Confirm your transaction:\n\n"
        f"Type: {transaction_type.title()}\n"
        f"Amount: {currency} {data['amount']}\n"
        f"Category: {data['category']}\n"
        f"Description: {description}\n"
        f"Date: {transaction_date.isoformat()}"
    )
    await message.answer(summary, reply_markup=_confirmation_keyboard())


@router.message(TransactionFlow.transaction_date, F.text)
async def transaction_date(message: Message, state: FSMContext) -> None:
    data = await state.get_data()
    parsed = _parse_transaction_date(message.text or "", str(data.get("timezone", "UTC")))
    if parsed is None:
        await message.answer("That date is invalid. Use YYYY-MM-DD, for example 2026-12-11.")
        return
    await _show_transaction_confirmation(message, state, parsed)


@router.callback_query(TransactionFlow.transaction_date, F.data == "tx:today")
async def transaction_today(callback: CallbackQuery, state: FSMContext) -> None:
    await callback.answer()
    if isinstance(callback.message, Message):
        data = await state.get_data()
        await _show_transaction_confirmation(
            callback.message,
            state,
            _today(str(data.get("timezone", "UTC"))),
        )


@router.callback_query(TransactionFlow.confirmation, F.data == "tx:cancel")
async def cancel_transaction_confirmation(callback: CallbackQuery, state: FSMContext) -> None:
    await state.clear()
    await callback.answer("Cancelled")
    if isinstance(callback.message, Message):
        await callback.message.edit_text("Transaction cancelled. Nothing was saved.")


@router.callback_query(TransactionFlow.confirmation, F.data == "tx:confirm")
async def confirm_transaction(callback: CallbackQuery, state: FSMContext, api: BackendApiClient) -> None:
    data = await state.get_data()
    if _is_expired(data):
        await state.clear()
        await callback.answer("This draft expired. Start again with /income or /expense.", show_alert=True)
        return
    try:
        result = await api.record_transaction(
            callback.from_user.id,
            str(data["transaction_type"]),
            str(data["amount"]),
            str(data.get("category", "")),
            str(data.get("description", "")),
            str(data["transaction_date"]),
            str(data["draft_id"]),
        )
    except BackendApiError as error:
        await callback.answer("Could not save this transaction", show_alert=True)
        if isinstance(callback.message, Message):
            await callback.message.answer(str(error))
        return
    currency = result.get("currency_code")
    amount_minor = result.get("amount_minor")
    expected_currency = data.get("currency_code")
    expected_amount_minor = _expected_minor_amount(
        data.get("amount"),
        expected_currency,
    )
    transaction_id = result.get("transaction_id")
    if (
        not isinstance(transaction_id, str)
        or re.fullmatch(
            r"[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}",
            transaction_id,
            re.IGNORECASE,
        )
        is None
        or not isinstance(currency, str)
        or currency != expected_currency
        or not isinstance(amount_minor, int)
        or isinstance(amount_minor, bool)
        or amount_minor != expected_amount_minor
        or not isinstance(result.get("duplicate"), bool)
    ):
        await callback.answer("Could not confirm the save", show_alert=True)
        if isinstance(callback.message, Message):
            await callback.message.answer(
                "The backend did not confirm a matching saved transaction. "
                "Your draft is still available; confirm again to retry safely."
            )
        return
    label = str(data["transaction_type"]).title()
    suffix = " (already recorded)" if result.get("duplicate") is True else ""
    await state.clear()
    await callback.answer("Saved")
    if isinstance(callback.message, Message):
        await callback.message.edit_text(
            f"{label} recorded successfully{suffix}: {_format_money(amount_minor, currency)}"
        )


def _report_keyboard(current_period: str) -> InlineKeyboardMarkup:
    labels = {"today": "Today", "last7": "7 days", "last30": "30 days"}
    buttons = [
        InlineKeyboardButton(
            text=f"{label} (current)" if period == current_period else label,
            callback_data=f"report:{period}",
        )
        for period, label in labels.items()
    ]
    return InlineKeyboardMarkup(inline_keyboard=[buttons])


def _format_category_breakdown(
    categories: object,
    currency: str,
) -> list[str]:
    if not isinstance(categories, list) or not categories:
        return []
    lines = ["  Categories:"]
    valid_items = [item for item in categories if isinstance(item, dict)]
    for item in valid_items:
        name = item.get("category")
        amount = item.get("amount_minor")
        percentage = item.get("percentage")
        if not isinstance(name, str) or not _is_minor_amount(amount):
            continue
        try:
            percentage_text = f"{Decimal(str(percentage)):.1f}%"
        except (InvalidOperation, ValueError):
            percentage_text = "0.0%"
        lines.append(f"  - {name}: {_format_money(amount, currency)} ({percentage_text})")
    return lines


def _format_financial_report(result: dict[str, object], title: str) -> str:
    timezone_name = result.get("timezone")
    timezone_name = timezone_name if isinstance(timezone_name, str) else "UTC"
    from_date = result.get("from_date", "")
    through_date = result.get("through_date", "")
    lines = [
        title,
        f"Dates: {from_date} to {through_date} ({timezone_name})",
    ]
    currencies = result.get("currencies")
    if result.get("has_activity") is not True:
        lines.append("\nNo income, expense, borrowing, repayment, lending, or collection activity in this period.")
    if not isinstance(currencies, list) or not currencies:
        return "\n".join(lines)[:4000]

    valid_currencies = [item for item in currencies if isinstance(item, dict)]
    for report in valid_currencies:
        currency = report.get("currency_code")
        if not isinstance(currency, str):
            continue
        income = report.get("income_minor", 0)
        expense = report.get("expense_minor", 0)
        income_count = report.get("income_count", 0)
        expense_count = report.get("expense_count", 0)
        net_cash_flow = report.get("net_cash_flow_minor", 0)
        if (
            not all(_is_minor_amount(value) for value in (income, expense, net_cash_flow))
            or not isinstance(income_count, int)
            or not isinstance(expense_count, int)
        ):
            continue

        lines.extend(
            [
                f"\n{currency}",
                f"Income: {_format_money(income, currency)} ({income_count} transactions)",
            ]
        )
        lines.extend(_format_category_breakdown(report.get("income_categories"), currency))
        lines.append(f"Expenses: {_format_money(expense, currency)} ({expense_count} transactions)")
        lines.extend(_format_category_breakdown(report.get("expense_categories"), currency))
        lines.extend(
            [
                f"Net cash flow: {_format_money(net_cash_flow, currency)}",
                f"Transactions: {income_count} income, {expense_count} expense",
            ]
        )

        highest_expense = report.get("highest_expense")
        if isinstance(highest_expense, dict):
            highest_amount = highest_expense.get("amount_minor")
            description = highest_expense.get("description", "")
            if isinstance(highest_amount, int):
                lines.append(
                    f"Highest expense: {_format_money(highest_amount, currency)}"
                    + (f" - {description}" if isinstance(description, str) and description else "")
                )

        debt_values = (
            "outstanding_debt_minor",
            "outstanding_credit_minor",
            "borrowed_principal_minor",
            "repaid_principal_minor",
            "lent_principal_minor",
            "collected_principal_minor",
        )
        amounts = {key: report.get(key, 0) for key in debt_values}
        if not all(_is_minor_amount(value) for value in amounts.values()):
            continue
        lines.extend(
            [
                "Debt & credit:",
                f"  Outstanding debt: {_format_money(amounts['outstanding_debt_minor'], currency)}",
                f"  Outstanding credit: {_format_money(amounts['outstanding_credit_minor'], currency)}",
                f"  Principal borrowed: {_format_money(amounts['borrowed_principal_minor'], currency)}",
                f"  Principal repaid: {_format_money(amounts['repaid_principal_minor'], currency)}",
                f"  Principal lent: {_format_money(amounts['lent_principal_minor'], currency)}",
                f"  Principal collected: {_format_money(amounts['collected_principal_minor'], currency)}",
            ]
        )
    return "\n".join(lines)


def _split_report_text(report_text: str, max_characters: int = 3600) -> list[str]:
    chunks: list[str] = []
    current = ""
    for line in report_text.splitlines():
        if len(line) > max_characters:
            if current:
                chunks.append(current)
                current = ""
            for offset in range(0, len(line), max_characters):
                chunks.append(line[offset : offset + max_characters])
            continue
        candidate = f"{current}\n{line}" if current else line
        if len(candidate) > max_characters:
            chunks.append(current)
            current = line
        else:
            current = candidate
    if current:
        chunks.append(current)
    return chunks or [""]


_REPORT_TITLES = {
    "today": "Today's financial report",
    "last7": "Last 7 days' financial report",
    "last30": "Last 30 days' financial report",
}


async def _show_summary(message: Message, api: BackendApiClient, period: str) -> None:
    if not await _require_private(message):
        return
    try:
        result = await api.summary(message.from_user.id, period)
    except BackendApiError as error:
        await message.answer(str(error))
        return
    chunks = _split_report_text(_format_financial_report(result, _REPORT_TITLES[period]))
    for index, chunk in enumerate(chunks):
        await message.answer(
            chunk,
            reply_markup=_report_keyboard(period) if index == 0 else None,
        )


@router.message(Command("today", ignore_case=True))
async def today(message: Message, api: BackendApiClient) -> None:
    await _show_summary(message, api, "today")


@router.message(Command("l7", ignore_case=True))
async def last_7_days(message: Message, api: BackendApiClient) -> None:
    await _show_summary(message, api, "last7")


@router.message(Command("l30", ignore_case=True))
async def last_30_days(message: Message, api: BackendApiClient) -> None:
    await _show_summary(message, api, "last30")


@router.callback_query(F.data.startswith("report:"))
async def navigate_financial_report(callback: CallbackQuery, api: BackendApiClient) -> None:
    period = (callback.data or "").split(":", 1)[-1]
    if period not in _REPORT_TITLES:
        await callback.answer("Invalid report period", show_alert=True)
        return
    if isinstance(callback.message, Message) and callback.message.chat.type != "private":
        await callback.answer("Open reports in a private chat with the bot.", show_alert=True)
        return
    try:
        result = await api.summary(callback.from_user.id, period)
    except BackendApiError as error:
        await callback.answer("Report could not be loaded", show_alert=True)
        if isinstance(callback.message, Message):
            await callback.message.answer(str(error))
        return
    await callback.answer()
    if isinstance(callback.message, Message):
        chunks = _split_report_text(_format_financial_report(result, _REPORT_TITLES[period]))
        await callback.message.edit_text(
            chunks[0],
            reply_markup=_report_keyboard(period),
        )
        for chunk in chunks[1:]:
            await callback.message.answer(chunk)
