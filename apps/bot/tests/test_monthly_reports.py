import asyncio
import re
from datetime import date
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from aiogram import Bot
from aiogram.filters import Command, CommandObject
from aiogram.fsm.context import FSMContext
from aiogram.fsm.storage.base import StorageKey
from aiogram.fsm.storage.memory import MemoryStorage
from aiogram.types import Chat, Message, MessageEntity
from openpyxl import load_workbook

from finance_tracker_bot.routers.monthly_reports import (
    MonthlyReportFlow,
    export_monthly_report,
    parse_report_month,
    receive_report_month,
    require_report_format_button,
    start_monthly_report,
)
from finance_tracker_bot.services.api_client import BackendApiError
from finance_tracker_bot.services.financial_reports import (
    generate_excel_report,
    generate_pdf_report,
)


def _activity() -> dict[str, object]:
    return {
        "period": "month",
        "timezone": "Asia/Dhaka",
        "from_date": "2026-09-01",
        "through_date": "2026-09-30",
        "total_records": 1,
        "has_more": False,
        "records": [
            {
                "record_id": "95000000-0000-4000-8000-000000000001",
                "occurred_at": "2026-09-02T03:00:00+06:00",
                "date": "2026-09-02",
                "kind": "transaction",
                "type": "expense",
                "category": "Food",
                "description": "Lunch",
                "currency_code": "BDT",
                "amount_minor": "1250",
                "principal_minor": None,
                "interest_minor": None,
                "fees_minor": None,
                "balance_after_minor": None,
                "account_name": "Cash",
                "related_id": None,
                "related_transaction_ids": [],
                "status": "posted",
                "is_reversal": False,
                "source": "telegram",
            }
        ],
        "currencies": [
            {
                "currency_code": "BDT",
                "income_minor": "0",
                "expense_minor": "1250",
                "debt_received_minor": "0",
                "credit_given_minor": "0",
                "debt_repaid_minor": "0",
                "credit_collected_minor": "0",
                "net_cash_flow_minor": "-1250",
                "outstanding_debt_minor": "0",
                "outstanding_credit_minor": "0",
                "closing_balance_minor": "-1250",
            }
        ],
        "accounts": [
            {
                "account_id": "95000000-0000-4000-8000-000000000002",
                "name": "Cash",
                "account_type": "cash",
                "account_class": "asset",
                "currency_code": "BDT",
                "closing_balance_minor": "-1250",
            }
        ],
    }


def _state() -> FSMContext:
    return FSMContext(
        storage=MemoryStorage(),
        key=StorageKey(bot_id=1, chat_id=2, user_id=3),
    )


def test_month_parser_accepts_supported_formats_and_rejects_invalid_months() -> None:
    assert parse_report_month("September 2026") == date(2026, 9, 1)
    assert parse_report_month("2026-09") == date(2026, 9, 1)
    assert parse_report_month("Sep 2026") == date(2026, 9, 1)
    assert parse_report_month("December", default_year=2026) == date(2026, 12, 1)
    assert parse_report_month("Dec", default_year=2026) == date(2026, 12, 1)
    assert parse_report_month("2026-13") is None
    assert parse_report_month("2026-09-01") is None
    assert parse_report_month("September") is None


def test_month_command_filter_accepts_all_case_variants_and_arguments() -> None:
    async def run_test() -> None:
        bot = Bot(token="123456:ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijk")
        try:
            for text in (
                "/month",
                "/Month",
                "/MONTH",
                "/month December",
                "/Month December",
                "/month 2026-12",
            ):
                command_end = text.find(" ")
                if command_end < 0:
                    command_end = len(text)
                message = Message.model_construct(
                    text=text,
                    entities=[
                        MessageEntity(
                            type="bot_command",
                            offset=0,
                            length=command_end,
                        )
                    ],
                )
                match = await Command("month", ignore_case=True)(message, bot)

                assert match is not None
                assert match["command"].command.casefold() == "month"
                expected_args = text.split(" ", maxsplit=1)[1] if " " in text else None
                assert match["command"].args == expected_args
                state = _state()
                response = AsyncMock()
                start_message = SimpleNamespace(
                    chat=SimpleNamespace(type="private"),
                    from_user=SimpleNamespace(id=73),
                    answer=response,
                )
                with patch(
                    "finance_tracker_bot.routers.monthly_reports._reporting_year",
                    return_value=2026,
                ):
                    await start_monthly_report(start_message, state, match["command"])
                if expected_args is None:
                    assert await state.get_state() == MonthlyReportFlow.month
                    assert "Which month's financial history" in response.await_args.args[0]
                else:
                    assert await state.get_state() == MonthlyReportFlow.format
                    assert (await state.get_data())["month_start"] == "2026-12-01"
        finally:
            await bot.session.close()

    asyncio.run(run_test())


def test_month_flow_asks_for_month_then_inline_export_format() -> None:
    async def run_test() -> None:
        state = _state()
        start_message = SimpleNamespace(
            chat=SimpleNamespace(type="private"),
            from_user=SimpleNamespace(id=73),
            answer=AsyncMock(),
        )
        await start_monthly_report(start_message, state, CommandObject())
        assert await state.get_state() == MonthlyReportFlow.month
        assert "Which month's financial history" in start_message.answer.await_args.args[0]

        month_message = SimpleNamespace(
            chat=SimpleNamespace(type="private"),
            from_user=SimpleNamespace(id=73),
            text="September 2026",
            answer=AsyncMock(),
        )
        await receive_report_month(month_message, state)

        assert await state.get_state() == MonthlyReportFlow.format
        assert "Selected month: September 2026" in month_message.answer.await_args.args[0]
        keyboard = month_message.answer.await_args.kwargs["reply_markup"]
        callbacks = [button.callback_data for row in keyboard.inline_keyboard for button in row]
        assert callbacks == ["monthly:pdf", "monthly:xlsx"]
        assert (await state.get_data())["month_start"] == "2026-09-01"

    asyncio.run(run_test())


def test_month_command_argument_selects_month_and_allows_correction() -> None:
    async def run_test() -> None:
        state = _state()
        answer = AsyncMock()
        message = SimpleNamespace(
            chat=SimpleNamespace(type="private"),
            from_user=SimpleNamespace(id=73),
            answer=answer,
        )
        command = CommandObject(args="December")

        with patch(
            "finance_tracker_bot.routers.monthly_reports._reporting_year",
            return_value=2026,
        ):
            await start_monthly_report(message, state, command)

        assert await state.get_state() == MonthlyReportFlow.format
        assert (await state.get_data())["month_start"] == "2026-12-01"
        assert "Selected month: December 2026" in answer.await_args.args[0]
        assert answer.await_args.kwargs["reply_markup"] is not None

        correction = SimpleNamespace(
            chat=SimpleNamespace(type="private"),
            from_user=SimpleNamespace(id=73),
            text="2026-11",
            answer=AsyncMock(),
        )
        with patch(
            "finance_tracker_bot.routers.monthly_reports._reporting_year",
            return_value=2026,
        ):
            await require_report_format_button(correction, state)

        assert (await state.get_data())["month_start"] == "2026-11-01"
        assert "Selected month: November 2026" in correction.answer.await_args.args[0]

    asyncio.run(run_test())


def test_month_flow_rejects_invalid_input_without_advancing() -> None:
    async def run_test() -> None:
        state = _state()
        await state.set_state(MonthlyReportFlow.month)
        message = SimpleNamespace(
            chat=SimpleNamespace(type="private"),
            from_user=SimpleNamespace(id=73),
            text="2026-19",
            answer=AsyncMock(),
        )

        await receive_report_month(message, state)

        assert await state.get_state() == MonthlyReportFlow.month
        assert "valid month and year" in message.answer.await_args.args[0]

    asyncio.run(run_test())


def test_pdf_export_creates_a_valid_document_with_taka_font() -> None:
    result = generate_pdf_report(_activity(), "September 2026")

    assert result.startswith(b"%PDF-")
    assert result.rstrip().endswith(b"%%EOF")
    assert len(result) > 2_000


def test_pdf_table_paginates_long_history() -> None:
    report = _activity()
    original = report["records"][0]
    report["records"] = [
        {
            **original,
            "record_id": f"95000000-0000-4000-8000-{index:012d}",
            "occurred_at": f"2026-09-{index % 30 + 1:02d}T03:00:00+06:00",
            "date": f"2026-09-{index % 30 + 1:02d}",
            "description": f"Paginated financial activity row {index}",
        }
        for index in range(120)
    ]

    result = generate_pdf_report(report, "September 2026")

    assert len(re.findall(rb"/Type\s*/Page\b", result)) > 1


def test_excel_export_is_a_real_workbook_with_required_sheets_and_rows() -> None:
    content = generate_excel_report(_activity(), "September 2026")
    workbook = load_workbook(BytesIO(content), data_only=True)

    assert workbook.sheetnames == ["Overview", "Transactions"]
    assert workbook["Overview"]["B2"].value == "September 2026"
    assert workbook["Overview"]["B7"].value == 0
    assert workbook["Overview"]["C7"].value == 12.5
    assert workbook["Transactions"].max_row == 2
    assert workbook["Transactions"]["B2"].value.date() == date(2026, 9, 2)
    assert workbook["Transactions"]["C2"].value == "Expense"
    assert workbook["Transactions"]["G2"].value == 12.5
    assert workbook["Transactions"].auto_filter.ref == "A1:I2"
    workbook.close()


def test_empty_month_still_produces_valid_pdf_and_xlsx_exports() -> None:
    report = _activity()
    report["records"] = []
    summary = report["currencies"][0]
    for key in (
        "income_minor",
        "expense_minor",
        "debt_received_minor",
        "credit_given_minor",
        "debt_repaid_minor",
        "credit_collected_minor",
        "net_cash_flow_minor",
        "closing_balance_minor",
        "outstanding_debt_minor",
        "outstanding_credit_minor",
    ):
        summary[key] = "0"
    report["accounts"] = []

    pdf = generate_pdf_report(report, "September 2026")
    workbook_bytes = generate_excel_report(report, "September 2026")
    workbook = load_workbook(BytesIO(workbook_bytes), data_only=True)

    assert pdf.startswith(b"%PDF-")
    assert workbook.sheetnames == ["Overview", "Transactions"]
    assert workbook["Transactions"].max_row == 1
    workbook.close()


def test_export_callback_sends_requested_file_and_clears_state() -> None:
    async def run_test() -> None:
        state = _state()
        await state.update_data(month_start="2026-09-01", month_label="September 2026")
        await state.set_state(MonthlyReportFlow.format)
        message = Message.model_construct(
            chat=Chat.model_construct(type="private", id=100),
            message_id=1,
        )
        answer_document = AsyncMock()
        callback = SimpleNamespace(
            data="monthly:xlsx",
            message=message,
            from_user=SimpleNamespace(id=73),
            answer=AsyncMock(),
        )
        api = SimpleNamespace(financial_activity=AsyncMock(return_value=_activity()))

        with (
            patch.object(Message, "answer_document", new=answer_document),
            patch(
                "finance_tracker_bot.routers.monthly_reports.generate_excel_report",
                return_value=b"valid-xlsx",
            ),
        ):
            await export_monthly_report(callback, state, api)

        api.financial_activity.assert_awaited_once_with(73, "month", "2026-09-01")
        answer_document.assert_awaited_once()
        document = answer_document.await_args.args[0]
        assert document.filename == "Spud_Finance_Report_September_2026.xlsx"
        assert "Successfully delivered" in answer_document.await_args.kwargs["caption"]
        assert await state.get_state() is None

    asyncio.run(run_test())


def test_empty_month_reports_no_activity_without_sending_a_file() -> None:
    async def run_test() -> None:
        state = _state()
        await state.update_data(month_start="2026-09-01", month_label="September 2026")
        await state.set_state(MonthlyReportFlow.format)
        message = Message.model_construct(
            chat=Chat.model_construct(type="private", id=100),
            message_id=1,
        )
        answer = AsyncMock()
        answer_document = AsyncMock()
        callback = SimpleNamespace(
            data="monthly:pdf",
            message=message,
            from_user=SimpleNamespace(id=73),
            answer=AsyncMock(),
        )
        activity = _activity()
        activity["records"] = []
        api = SimpleNamespace(financial_activity=AsyncMock(return_value=activity))

        with (
            patch.object(Message, "answer", new=answer),
            patch.object(Message, "answer_document", new=answer_document),
        ):
            await export_monthly_report(callback, state, api)

        assert "No financial activity was found" in answer.await_args.args[0]
        answer_document.assert_not_awaited()

    asyncio.run(run_test())


def test_pdf_export_callback_delivers_pdf_document() -> None:
    async def run_test() -> None:
        state = _state()
        await state.update_data(month_start="2026-09-01", month_label="September 2026")
        await state.set_state(MonthlyReportFlow.format)
        message = Message.model_construct(
            chat=Chat.model_construct(type="private", id=100),
            message_id=1,
        )
        answer_document = AsyncMock()
        callback = SimpleNamespace(
            data="monthly:pdf",
            message=message,
            from_user=SimpleNamespace(id=73),
            answer=AsyncMock(),
        )
        api = SimpleNamespace(financial_activity=AsyncMock(return_value=_activity()))

        with (
            patch.object(Message, "answer_document", new=answer_document),
            patch(
                "finance_tracker_bot.routers.monthly_reports.generate_pdf_report",
                return_value=b"%PDF-test",
            ),
        ):
            await export_monthly_report(callback, state, api)

        document = answer_document.await_args.args[0]
        assert document.filename == "Spud_Finance_Report_September_2026.pdf"
        assert "Successfully delivered" in answer_document.await_args.kwargs["caption"]

    asyncio.run(run_test())


def test_backend_failure_does_not_send_a_report_file() -> None:
    async def run_test() -> None:
        state = _state()
        await state.update_data(month_start="2026-09-01", month_label="September 2026")
        await state.set_state(MonthlyReportFlow.format)
        message = Message.model_construct(
            chat=Chat.model_construct(type="private", id=100),
            message_id=1,
        )
        answer = AsyncMock()
        answer_document = AsyncMock()
        callback = SimpleNamespace(
            data="monthly:pdf",
            message=message,
            from_user=SimpleNamespace(id=73),
            answer=AsyncMock(),
        )
        api = SimpleNamespace(
            financial_activity=AsyncMock(side_effect=BackendApiError("Backend unavailable"))
        )

        with (
            patch.object(Message, "answer", new=answer),
            patch.object(Message, "answer_document", new=answer_document),
        ):
            await export_monthly_report(callback, state, api)

        answer.assert_awaited_once_with("Backend unavailable")
        answer_document.assert_not_awaited()
        assert await state.get_state() is None

    asyncio.run(run_test())
