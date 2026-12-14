import asyncio
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

from aiogram.types import Chat, Message
from finance_tracker_bot.routers.health import (
    _format_financial_report,
    _split_report_text,
    last_30_days,
    last_7_days,
    navigate_financial_report,
    today,
)
from finance_tracker_bot.services.financial_reports import format_activity_report


def _report(has_activity: bool = True) -> dict[str, object]:
    return {
        "period": "today",
        "timezone": "Asia/Dhaka",
        "from_date": "2026-12-11",
        "through_date": "2026-12-11",
        "has_activity": has_activity,
        "currencies": [
            {
                "currency_code": "BDT",
                "income_minor": "100900",
                "income_count": 3,
                "income_categories": [
                    {"category": "Salary", "amount_minor": "100000", "percentage": 99.1},
                    {"category": "Uncategorized", "amount_minor": "900", "percentage": 0.9},
                ],
                "expense_minor": "21500",
                "expense_count": 3,
                "expense_categories": [
                    {"category": "Food", "amount_minor": "20000", "percentage": 93.0},
                    {"category": "Uncategorized", "amount_minor": "1500", "percentage": 7.0},
                ],
                "net_cash_flow_minor": "79400",
                "highest_expense": {
                    "amount_minor": 20000,
                    "description": "Groceries",
                    "transaction_date": "2026-12-11T00:00:00+06:00",
                },
                "outstanding_debt_minor": "35000",
                "outstanding_credit_minor": "25000",
                "borrowed_principal_minor": "50000",
                "repaid_principal_minor": "15000",
                "lent_principal_minor": "30000",
                "collected_principal_minor": "5000",
            }
        ],
    }


def _activity() -> dict[str, object]:
    records = [
        {
            "record_id": "4",
            "occurred_at": "2026-12-11T12:00:00+06:00",
            "date": "2026-12-11",
            "type": "credit_given",
            "category": "Credit given",
            "description": "Lent to Sam",
            "currency_code": "BDT",
            "amount_minor": "10000",
            "status": "settled",
            "is_reversal": False,
            "account_name": "Cash",
        },
        {
            "record_id": "1",
            "occurred_at": "2026-12-10T12:00:00+06:00",
            "date": "2026-12-10",
            "type": "expense",
            "category": "Transport",
            "description": "",
            "currency_code": "BDT",
            "amount_minor": "2000",
            "status": "posted",
            "is_reversal": False,
            "account_name": "Cash",
        },
        {
            "record_id": "2",
            "occurred_at": "2026-12-11T10:00:00+06:00",
            "date": "2026-12-11",
            "type": "income",
            "category": "Salary",
            "description": "Pay",
            "currency_code": "BDT",
            "amount_minor": "50000",
            "status": "posted",
            "is_reversal": False,
            "account_name": "Bank",
        },
        {
            "record_id": "3",
            "occurred_at": "2026-12-11T11:00:00+06:00",
            "date": "2026-12-11",
            "type": "debt_received",
            "category": "Debt received",
            "description": "Borrowed from Alex",
            "currency_code": "BDT",
            "amount_minor": "20000",
            "status": "outstanding",
            "is_reversal": False,
            "account_name": "Cash",
        },
    ]
    return {
        "period": "last7",
        "timezone": "Asia/Dhaka",
        "from_date": "2026-12-05",
        "through_date": "2026-12-11",
        "snapshot_at": "2026-12-11T12:00:00+06:00",
        "total_records": len(records),
        "has_more": False,
        "records": records,
        "currencies": [
            {
                "currency_code": "BDT",
                "income_minor": "50000",
                "expense_minor": "2000",
                "debt_received_minor": "20000",
                "credit_given_minor": "10000",
                "debt_repaid_minor": "3000",
                "credit_collected_minor": "1000",
                "net_cash_flow_minor": "48000",
                "outstanding_debt_minor": "17000",
                "outstanding_credit_minor": "9000",
                "closing_balance_minor": "48000",
            }
        ],
        "accounts": [
            {
                "name": "Cash",
                "currency_code": "BDT",
                "closing_balance_minor": "10000",
            }
        ],
    }


def test_report_formatter_displays_categories_cashflow_and_principal_separately() -> None:
    text = _format_financial_report(_report(), "Today's financial report")

    assert "Today's financial report" in text
    assert "Dates: 2026-12-11 to 2026-12-11 (Asia/Dhaka)" in text
    assert "Income: BDT 1,009.00 (3 transactions)" in text
    assert "Salary: BDT 1,000.00 (99.1%)" in text
    assert "Expenses: BDT 215.00 (3 transactions)" in text
    assert "Net cash flow: BDT 794.00" in text
    assert "Highest expense: BDT 200.00 - Groceries" in text
    assert "Outstanding debt: BDT 350.00" in text
    assert "Outstanding credit: BDT 250.00" in text
    assert "Principal borrowed: BDT 500.00" in text
    assert "Principal repaid: BDT 150.00" in text
    assert "Principal lent: BDT 300.00" in text
    assert "Principal collected: BDT 50.00" in text


def test_empty_report_has_clear_message_and_zero_totals() -> None:
    report = _report(has_activity=False)
    report["currencies"] = [
        {
            "currency_code": "BDT",
            "income_minor": "0",
            "income_count": 0,
            "income_categories": [],
            "expense_minor": "0",
            "expense_count": 0,
            "expense_categories": [],
            "net_cash_flow_minor": "0",
            "highest_expense": None,
            "outstanding_debt_minor": "0",
            "outstanding_credit_minor": "0",
            "borrowed_principal_minor": "0",
            "repaid_principal_minor": "0",
            "lent_principal_minor": "0",
            "collected_principal_minor": "0",
        }
    ]

    text = _format_financial_report(report, "Today's financial report")

    assert "No income, expense, borrowing, repayment, lending, or collection activity" in text
    assert "Income: BDT 0.00 (0 transactions)" in text
    assert "Expenses: BDT 0.00 (0 transactions)" in text
    assert "Net cash flow: BDT 0.00" in text
    assert "Categories:" not in text
    assert "Highest expense:" not in text


def test_period_commands_request_today_last7_and_last30() -> None:
    async def run_test() -> None:
        api = SimpleNamespace(financial_activity=AsyncMock(return_value=_activity()))
        message = SimpleNamespace(
            chat=SimpleNamespace(type="private"),
            from_user=SimpleNamespace(id=73),
            answer=AsyncMock(),
        )

        await today(message, api)
        await last_7_days(message, api)
        await last_30_days(message, api)

        assert [call.args for call in api.financial_activity.await_args_list] == [
            (73, "today"),
            (73, "last7"),
            (73, "last30"),
        ]
        assert message.answer.await_count == 3

    asyncio.run(run_test())


def test_inline_navigation_loads_and_edits_selected_period() -> None:
    async def run_test() -> None:
        api = SimpleNamespace(financial_activity=AsyncMock(return_value=_activity()))
        edited_message = Message.model_construct(
            chat=Chat.model_construct(type="private", id=100),
        )
        edit_text = AsyncMock()
        callback = SimpleNamespace(
            data="report:last7",
            from_user=SimpleNamespace(id=73),
            message=edited_message,
            answer=AsyncMock(),
        )

        with patch.object(Message, "edit_text", new=edit_text):
            await navigate_financial_report(callback, api)

        api.financial_activity.assert_awaited_once_with(73, "last7")
        edit_text.assert_awaited_once()
        assert "Financial Report — Last 7 Days" in edit_text.await_args.args[0]

    asyncio.run(run_test())


def test_large_aggregate_amount_is_formatted_without_float_rounding() -> None:
    report = _report()
    currencies = report["currencies"]
    assert isinstance(currencies, list)
    currencies[0]["income_minor"] = "9225000000000100900"
    currencies[0]["net_cash_flow_minor"] = "9225000000000079400"

    text = _format_financial_report(report, "Today's financial report")

    assert "Income: BDT 92,250,000,000,001,009.00" in text
    assert "Net cash flow: BDT 92,250,000,000,000,794.00" in text


def test_large_report_splits_without_dropping_categories() -> None:
    report_text = "\n".join(f"Category {index}: BDT 1.00 (1.0%)" for index in range(500))
    chunks = _split_report_text(report_text)

    assert len(chunks) > 1
    assert all(len(chunk) <= 3600 for chunk in chunks)
    assert "\n".join(chunks) == report_text
    assert "Category 499" in chunks[-1]


def test_single_long_report_line_is_split_without_loss() -> None:
    report_line = "x" * 4000
    chunks = _split_report_text(report_line)

    assert all(len(chunk) <= 3600 for chunk in chunks)
    assert "".join(chunks) == report_line


def test_detailed_activity_includes_every_type_oldest_first_and_summary_last() -> None:
    report = _activity()
    text = format_activity_report(report, "Last 7 Days")

    assert "📊 Financial Report — Last 7 Days" in text
    assert "10 Dec - 🟥 ৳20.00 - No note" in text
    assert "11 Dec - 🟩 ৳500.00 - Pay" in text
    assert "11 Dec - 🟧 ৳200.00 - Borrowed from Alex" in text
    assert "11 Dec - 🟦 ৳100.00 - Lent to Sam" in text
    assert text.index("10 Dec - 🟥") < text.index("11 Dec - 🟩")
    assert text.index("11 Dec - 🟦") < text.index("Financial Summary — BDT")
    assert "🟩 Total Income: ৳500.00" in text
    assert "🟥 Total Expenses: ৳20.00" in text
    assert "🟧 Debt Received: ৳200.00" in text
    assert "🟦 Credit Given: ৳100.00" in text
    assert "Debt Repaid: ৳30.00" in text
    assert "Credit Received Back: ৳10.00" in text
    assert "Net Cash Flow: ৳480.00" in text


def test_long_activity_preserves_rows_and_places_summary_at_the_end() -> None:
    report = _activity()
    base = report["records"][0]
    report["records"] = [
        {
            **base,
            "record_id": str(index),
            "occurred_at": f"2026-12-{index // 24 + 1:02d}T{index % 24:02d}:00:00+06:00",
            "date": "2026-12-10",
            "description": f"Activity row {index}",
        }
        for index in range(400)
    ]
    text = format_activity_report(report, "Last 30 Days")
    chunks = _split_report_text(text)

    assert len(chunks) > 1
    assert all(len(chunk) <= 3600 for chunk in chunks)
    assert sum(chunk.count("Activity row ") for chunk in chunks) == 400
    assert "Financial Summary — BDT" in chunks[-1]
    assert "Closing Balances by Account" in chunks[-1]


def test_settlements_transfers_and_reversals_are_reported_separately() -> None:
    report = _activity()
    base = report["records"][0]
    report["records"] = [
        {
            **base,
            "record_id": str(index),
            "occurred_at": f"2026-12-11T{index:02d}:00:00+06:00",
            "date": "2026-12-11",
            "type": record_type,
            "amount_minor": "-1000" if record_type == "reversal_expense" else "1000",
            "description": record_type,
            "status": "reversed" if record_type == "reversed_income" else "posted",
            "is_reversal": record_type.startswith("reversal_"),
        }
        for index, record_type in enumerate(
            (
                "debt_repaid",
                "credit_collected",
                "transfer",
                "reversal_expense",
                "reversed_income",
            )
        )
    ]

    text = format_activity_report(report, "Today")

    assert "🟧 ৳10.00 - debt_repaid" in text
    assert "🟦 ৳10.00 - credit_collected" in text
    assert "🔄 ৳10.00 - transfer" in text
    assert "↩️ -৳10.00 - reversal_expense" in text
    assert "Later reversed — reversed_income" in text
