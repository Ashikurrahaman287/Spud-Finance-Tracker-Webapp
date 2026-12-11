import re
import time
from datetime import date, datetime, timezone
from decimal import Decimal, InvalidOperation
from uuid import uuid4
from zoneinfo import ZoneInfo

from aiogram import F, Router
from aiogram.filters import Command, CommandObject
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
    BotCommand(command="help", description="Show available commands"),
    BotCommand(command="income", description="Record income"),
    BotCommand(command="expense", description="Record an expense"),
    BotCommand(command="debt", description="Manage money you owe"),
    BotCommand(command="credit", description="Manage money owed to you"),
    BotCommand(command="cancel", description="Cancel the current entry"),
    BotCommand(command="today", description="Today's transactions"),
    BotCommand(command="l7", description="Transactions from last 7 days"),
    BotCommand(command="l30", description="Transactions from last 30 days"),
    BotCommand(command="link", description="Link your web account"),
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


def _format_money(amount_minor: int, currency: str) -> str:
    digits = _minor_units(currency)
    amount = Decimal(amount_minor) / (10**digits)
    return f"{currency} {amount:,.{digits}f}"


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


@router.message(Command("start", ignore_case=True))
async def start(message: Message) -> None:
    await message.answer("Welcome to Spud Finance Tracker. Use /help to see commands and setup requirements.")


@router.message(Command("help", ignore_case=True))
async def help_command(message: Message) -> None:
    command_list = "\n".join(f"/{command.command} - {command.description}" for command in BOT_COMMANDS)
    await message.answer(
        "Spud Finance Tracker commands:\n\n"
        f"{command_list}\n\n"
        "Use /income, /expense, /debt, or /credit to manage your finances. "
        "Review each operation before it is saved. Use /cancel to discard an unfinished entry. "
        "Your Telegram account must first be linked to your web account. "
        "Do not send passwords or payment credentials here."
    )


@router.message(Command("link", ignore_case=True))
async def link(message: Message, command: CommandObject, api: BackendApiClient) -> None:
    if not await _require_private(message):
        return
    token = (command.args or "").strip()
    if not re.fullmatch(r"[a-fA-F0-9]{64}", token):
        await message.answer(
            "To link your account, sign in to the Finance Tracker website, open Settings, "
            "generate a one-time Telegram pairing code, then send /link followed by that code here. "
            "The code expires in 10 minutes."
        )
        return

    telegram_user = message.from_user
    try:
        await api.pair(
            token,
            telegram_user.id,
            telegram_user.username,
            telegram_user.first_name,
            telegram_user.last_name,
        )
    except BackendApiError as error:
        await message.answer(str(error))
        return
    await message.answer("Your Telegram account is now linked. Use /help to see the available commands.")


@router.message(Command("settings", ignore_case=True))
async def settings(message: Message) -> None:
    await message.answer(
        "Manage your profile, preferred currency, and workspace on the Finance Tracker website. "
        "To connect Telegram, generate a one-time pairing code in website Settings, then use /link <code>."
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
    if not isinstance(currency, str) or not isinstance(amount_minor, int):
        await callback.answer("The backend response was invalid", show_alert=True)
        return
    label = str(data["transaction_type"]).title()
    suffix = " (already recorded)" if result.get("duplicate") is True else ""
    await state.clear()
    await callback.answer("Saved")
    if isinstance(callback.message, Message):
        await callback.message.edit_text(
            f"{label} recorded successfully{suffix}: {_format_money(amount_minor, currency)}"
        )


async def _show_summary(message: Message, api: BackendApiClient, period: str, title: str) -> None:
    if not await _require_private(message):
        return
    user = message.from_user
    try:
        result = await api.summary(user.id, period)
    except BackendApiError as error:
        await message.answer(str(error))
        return

    timezone = result.get("timezone", "UTC")
    try:
        zone = ZoneInfo(timezone)
    except (ValueError, TypeError):
        zone = ZoneInfo("UTC")

    lines = [f"{title} ({timezone})"]
    totals = result.get("totals", [])
    if isinstance(totals, list) and totals:
        lines.append("\nTotals:")
        for item in totals:
            if not isinstance(item, dict):
                continue
            currency = item.get("currency_code")
            amount = item.get("amount_minor")
            transaction_type = item.get("transaction_type")
            count = item.get("count")
            if isinstance(currency, str) and isinstance(amount, int) and isinstance(transaction_type, str):
                lines.append(f"- {transaction_type.title()}: {_format_money(amount, currency)} ({count} entries)")
    else:
        lines.append("\nNo income or expenses in this period.")

    transactions = result.get("transactions", [])
    if isinstance(transactions, list) and transactions:
        lines.append("\nRecent entries:")
        for item in transactions[:20]:
            if not isinstance(item, dict):
                continue
            currency = item.get("currency_code")
            amount = item.get("amount_minor")
            transaction_type = item.get("transaction_type")
            description = item.get("description", "")
            timestamp = item.get("transaction_date")
            if not isinstance(currency, str) or not isinstance(amount, int) or not isinstance(transaction_type, str):
                continue
            try:
                date_text = str(timestamp)
                date_text = datetime.fromisoformat(date_text.replace("Z", "+00:00")).astimezone(zone).strftime("%b %d %H:%M")
            except (TypeError, ValueError):
                date_text = ""
            lines.append(f"- {date_text} {transaction_type}: {_format_money(amount, currency)} — {description}")
    await message.answer("\n".join(lines)[:4000])


@router.message(Command("today", ignore_case=True))
async def today(message: Message, api: BackendApiClient) -> None:
    await _show_summary(message, api, "today", "Today's transactions")


@router.message(Command("l7", ignore_case=True))
async def last_7_days(message: Message, api: BackendApiClient) -> None:
    await _show_summary(message, api, "last7", "Last 7 days")


@router.message(Command("l30", ignore_case=True))
async def last_30_days(message: Message, api: BackendApiClient) -> None:
    await _show_summary(message, api, "last30", "Last 30 days")
