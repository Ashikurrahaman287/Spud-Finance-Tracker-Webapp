import asyncio
import logging
import re
from datetime import date, datetime
from typing import Callable
from zoneinfo import ZoneInfo

from aiogram import F, Router
from aiogram.exceptions import TelegramAPIError
from aiogram.filters import Command, CommandObject
from aiogram.fsm.context import FSMContext
from aiogram.fsm.state import State, StatesGroup
from aiogram.types import (
    BufferedInputFile,
    CallbackQuery,
    InlineKeyboardButton,
    InlineKeyboardMarkup,
    Message,
)

from ..services.api_client import BackendApiClient, BackendApiError
from ..services.financial_reports import generate_excel_report, generate_pdf_report

router = Router(name="monthly_reports")
logger = logging.getLogger(__name__)
_MAX_TELEGRAM_DOCUMENT_BYTES = 45 * 1024 * 1024
_MONTH_PATTERN = re.compile(r"^(?:(\d{4})-(\d{2})|([A-Za-z]+)(?:\s+(\d{4}))?)$")
_MONTHS = {
    name.casefold(): index
    for index, name in enumerate(
        (
            "January", "February", "March", "April", "May", "June",
            "July", "August", "September", "October", "November", "December",
        ),
        1,
    )
}
_MONTHS.update({name[:3].casefold(): number for name, number in _MONTHS.items()})


class MonthlyReportFlow(StatesGroup):
    month = State()
    format = State()
    generating = State()


def parse_report_month(value: str, *, default_year: int | None = None) -> date | None:
    match = _MONTH_PATTERN.fullmatch(value.strip())
    if match is None:
        return None
    if match.group(1) is not None:
        year, month = int(match.group(1)), int(match.group(2))
    else:
        month_name, year_text = match.group(3), match.group(4)
        if month_name is None:
            return None
        month = _MONTHS.get(month_name.casefold(), 0)
        if year_text is None:
            if default_year is None:
                return None
            year = default_year
        else:
            year = int(year_text)
    if year < 1900 or year > 9998 or month < 1 or month > 12:
        return None
    return date(year, month, 1)


def _reporting_year() -> int:
    return datetime.now(ZoneInfo("Asia/Dhaka")).year


def _format_keyboard() -> InlineKeyboardMarkup:
    return InlineKeyboardMarkup(
        inline_keyboard=[
            [
                InlineKeyboardButton(text="PDF", callback_data="monthly:pdf"),
                InlineKeyboardButton(text="Excel (.xlsx)", callback_data="monthly:xlsx"),
            ]
        ]
    )


async def _private_message(message: Message) -> bool:
    if message.chat.type != "private":
        await message.answer("For privacy, generate reports in a private chat with the bot.")
        return False
    return message.from_user is not None


async def _offer_export_formats(
    message: Message,
    state: FSMContext,
    month_start: date,
) -> None:
    month_label = month_start.strftime("%B %Y")
    await state.update_data(
        month_start=month_start.isoformat(),
        month_label=month_label,
    )
    await state.set_state(MonthlyReportFlow.format)
    await message.answer(
        f"Selected month: {month_label}.\n\n"
        "Choose your preferred report format, or send a different month and year to change it.",
        reply_markup=_format_keyboard(),
    )


@router.message(Command("month", ignore_case=True))
async def start_monthly_report(
    message: Message,
    state: FSMContext,
    command: CommandObject,
) -> None:
    if not await _private_message(message):
        return
    await state.clear()
    month_argument = (command.args or "").strip()
    if month_argument:
        month_start = parse_report_month(
            month_argument,
            default_year=_reporting_year(),
        )
        if month_start is None:
            await state.set_state(MonthlyReportFlow.month)
            await message.answer(
                "I couldn't recognize that month. Enter a month and year, such as "
                "December 2026 or 2026-12."
            )
            return
        await _offer_export_formats(message, state, month_start)
        return
    await state.set_state(MonthlyReportFlow.month)
    await message.answer(
        "📅 Which month's financial history would you like to export?\n\n"
        "Send a month and year, such as December 2026 or 2026-12."
    )


@router.message(MonthlyReportFlow.month, Command("cancel", ignore_case=True))
@router.message(MonthlyReportFlow.format, Command("cancel", ignore_case=True))
async def cancel_monthly_report(message: Message, state: FSMContext) -> None:
    await state.clear()
    await message.answer("Monthly report cancelled.")


@router.message(MonthlyReportFlow.month, F.text)
async def receive_report_month(message: Message, state: FSMContext) -> None:
    if not await _private_message(message):
        return
    if message.text is None:
        return
    month_start = parse_report_month(
        message.text,
        default_year=_reporting_year(),
    )
    if month_start is None:
        await message.answer(
            "Enter a valid month and year, such as December 2026 or 2026-12."
        )
        return
    await _offer_export_formats(message, state, month_start)


@router.message(MonthlyReportFlow.format, F.text)
async def require_report_format_button(message: Message, state: FSMContext) -> None:
    if not await _private_message(message) or message.text is None:
        return
    month_start = parse_report_month(
        message.text,
        default_year=_reporting_year(),
    )
    if month_start is None:
        await message.answer(
            "Choose PDF or Excel using the buttons above, or send a month and year "
            "such as December 2026 to change the selected month."
        )
        return
    await _offer_export_formats(message, state, month_start)


@router.callback_query(F.data.startswith("monthly:"))
async def export_monthly_report(
    callback: CallbackQuery,
    state: FSMContext,
    api: BackendApiClient,
) -> None:
    format_name = (callback.data or "").split(":", 1)[-1]
    if format_name not in {"pdf", "xlsx"}:
        await callback.answer("Unsupported report format.", show_alert=True)
        return
    if not isinstance(callback.message, Message):
        await callback.answer("Open /Month again to generate a report.", show_alert=True)
        return
    if callback.message.chat.type != "private":
        await callback.answer(
            "Generate private financial reports in a direct chat with the bot.",
            show_alert=True,
        )
        return
    if await state.get_state() != MonthlyReportFlow.format.state:
        await callback.answer("This report request expired. Use /Month to start again.", show_alert=True)
        return

    flow_data = await state.get_data()
    month_start = flow_data.get("month_start")
    month_label = flow_data.get("month_label")
    if not isinstance(month_start, str) or not isinstance(month_label, str):
        await state.clear()
        await callback.answer("This report request expired. Use /Month to start again.", show_alert=True)
        return

    await state.set_state(MonthlyReportFlow.generating)
    await callback.answer("Preparing your report…")
    try:
        activity = await api.financial_activity(
            callback.from_user.id,
            "month",
            month_start,
        )
        if not activity.get("records"):
            await callback.message.answer(
                f"No financial activity was found for {month_label}."
            )
            return
        generator: Callable[[dict[str, object], str], bytes]
        if format_name == "pdf":
            generator = generate_pdf_report
            extension = "pdf"
        else:
            generator = generate_excel_report
            extension = "xlsx"
        report_bytes = await asyncio.to_thread(generator, activity, month_label)
        if not report_bytes or len(report_bytes) > _MAX_TELEGRAM_DOCUMENT_BYTES:
            await callback.message.answer(
                "This monthly report exceeds Telegram's document size limit. Please contact support for assistance."
            )
            return
        filename = f"Spud_Finance_Report_{month_label.replace(' ', '_')}.{extension}"
        await callback.message.answer_document(
            BufferedInputFile(report_bytes, filename=filename),
            caption=f"Spud Finance Report — {month_label}\nSuccessfully delivered.",
        )
    except BackendApiError as error:
        await callback.message.answer(str(error))
    except (ImportError, OSError, RuntimeError, ValueError) as error:
        logger.error("Monthly report generation failed (%s)", type(error).__name__)
        await callback.message.answer(
            "The financial report could not be generated. Please try again later."
        )
    except TelegramAPIError as error:
        logger.warning("Monthly report delivery failed (%s)", type(error).__name__)
        await callback.message.answer(
            "Telegram could not deliver the report. Please try again later."
        )
    except Exception as error:
        logger.error("Monthly report request failed (%s)", type(error).__name__)
        await callback.message.answer(
            "The monthly report could not be completed. Please try again later."
        )
    finally:
        await state.clear()
