import re
from datetime import datetime
from decimal import Decimal, InvalidOperation
from zoneinfo import ZoneInfo

from aiogram import Router
from aiogram.filters import Command, CommandObject
from aiogram.types import BotCommand, Message

from ..services.api_client import BackendApiClient, BackendApiError

router = Router(name="finance")
BOT_COMMANDS = [
    BotCommand(command="start", description="Start the bot"),
    BotCommand(command="help", description="Show available commands"),
    BotCommand(command="debt", description="Record an expense"),
    BotCommand(command="income", description="Record income"),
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


def _parse_amount(raw: str) -> tuple[str, str] | None:
    parts = raw.strip().split(maxsplit=1)
    if len(parts) != 2 or not _AMOUNT_PATTERN.fullmatch(parts[0]):
        return None
    try:
        amount = Decimal(parts[0])
    except InvalidOperation:
        return None
    if not amount.is_finite() or amount <= 0 or len(parts[1].strip()) > 500:
        return None
    return format(amount, "f"), parts[1].strip()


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
        "Examples:\n"
        "/Debt 250 Lunch\n"
        "/Income 5000 Salary\n\n"
        "/Debt records an expense, not a loan/debt balance. "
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


async def _record(message: Message, command: CommandObject, api: BackendApiClient, kind: str) -> None:
    if not await _require_private(message):
        return
    parsed = _parse_amount(command.args or "")
    if parsed is None:
        await message.answer(f"Usage: /{kind} amount description\nExample: /{kind} 250 Lunch")
        return

    amount, description = parsed
    user = message.from_user
    try:
        result = await api.record_transaction(
            user.id,
            "income" if kind == "Income" else kind.lower(),
            amount,
            description,
            message.message_id,
        )
    except BackendApiError as error:
        await message.answer(str(error))
        return

    currency = result.get("currency_code")
    amount_minor = result.get("amount_minor")
    if not isinstance(currency, str) or not isinstance(amount_minor, int):
        await message.answer("The transaction was submitted, but the backend response was invalid. Check your website transaction history.")
        return
    label = "income" if kind == "Income" else "expense"
    response = f"Saved {label}: {_format_money(amount_minor, currency)} — {description}"
    if kind == "Debt":
        response += "\nThis is recorded as an expense; debt/loan balances are not supported."
    if result.get("duplicate") is True:
        response = f"This Telegram update was already recorded: {_format_money(amount_minor, currency)} — {description}"
    await message.answer(response)


@router.message(Command("debt", ignore_case=True))
async def debt(message: Message, command: CommandObject, api: BackendApiClient) -> None:
    await _record(message, command, api, "Debt")


@router.message(Command("income", ignore_case=True))
async def income(message: Message, command: CommandObject, api: BackendApiClient) -> None:
    await _record(message, command, api, "Income")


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
