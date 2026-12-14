import re
from datetime import date
from decimal import Decimal
from html import escape
from io import BytesIO
from pathlib import Path
from threading import Lock
from typing import Any


_ZERO_DECIMAL_CURRENCIES = {
    "BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW",
    "PYG", "RWF", "UGX", "UYI", "VND", "VUV", "XAF", "XOF", "XPF",
}
_THREE_DECIMAL_CURRENCIES = {"BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"}
_CURRENCY_SYMBOLS = {"BDT": "৳"}
_TYPE_LABELS = {
    "income": ("🟩", "Income"),
    "expense": ("🟥", "Expense"),
    "transfer": ("🔄", "Transfer"),
    "debt_received": ("🟧", "Debt received"),
    "debt_repaid": ("🟧", "Debt repaid"),
    "credit_given": ("🟦", "Credit given"),
    "credit_collected": ("🟦", "Credit received back"),
    "reversal_income": ("↩️", "Income reversal"),
    "reversal_expense": ("↩️", "Expense reversal"),
    "reversal_transfer": ("↩️", "Transfer reversal"),
    "reversed_income": ("🟩", "Income (later reversed)"),
    "reversed_expense": ("🟥", "Expense (later reversed)"),
    "reversed_transfer": ("🔄", "Transfer (later reversed)"),
}
_PDF_FONT_PATHS = (
    Path(r"C:\Windows\Fonts\Nirmala.ttf"),
    Path("/usr/share/fonts/truetype/noto/NotoSansBengali-Regular.ttf"),
)
_MAX_MESSAGE_LENGTH = 3600
_PDF_FONT_LOCK = Lock()
_INVALID_XML_CHARACTERS = re.compile(r"[\x00-\x08\x0B\x0C\x0E-\x1F]")


def _minor_units(currency: str) -> int:
    if currency in _ZERO_DECIMAL_CURRENCIES:
        return 0
    if currency in _THREE_DECIMAL_CURRENCIES:
        return 3
    return 2


def _as_integer(value: Any, field: str) -> int:
    if isinstance(value, bool):
        raise ValueError(f"Invalid financial report {field}.")
    try:
        amount = int(value)
    except (TypeError, ValueError) as error:
        raise ValueError(f"Invalid financial report {field}.") from error
    if isinstance(value, float) and not value.is_integer():
        raise ValueError(f"Invalid financial report {field}.")
    if isinstance(value, str) and re.fullmatch(r"-?\d+", value) is None:
        raise ValueError(f"Invalid financial report {field}.")
    return amount


def format_money_minor(value: Any, currency: str) -> str:
    minor = _as_integer(value, "amount")
    digits = _minor_units(currency)
    amount = Decimal(minor) / (10**digits)
    symbol = _CURRENCY_SYMBOLS.get(currency)
    if symbol:
        sign = "-" if minor < 0 else ""
        return f"{sign}{symbol}{abs(amount):,.{digits}f}"
    formatted = f"{amount:,.{digits}f}"
    return f"{currency} {formatted}"


def _date_label(value: Any, *, include_year: bool = False) -> str:
    if not isinstance(value, str):
        raise ValueError("Financial report row is missing its date.")
    try:
        parsed = date.fromisoformat(value[:10])
    except ValueError as error:
        raise ValueError("Financial report contains an invalid date.") from error
    return parsed.strftime("%d %b %Y" if include_year else "%d %b")


def _record_type(record: dict[str, Any]) -> tuple[str, str]:
    transaction_type = record.get("type")
    if not isinstance(transaction_type, str):
        raise ValueError("Financial report row is missing its type.")
    return _TYPE_LABELS.get(transaction_type, ("🔹", transaction_type.replace("_", " ").title()))


def _description(record: dict[str, Any]) -> str:
    description = record.get("description")
    if not isinstance(description, str) or not description.strip():
        description = "No note"
    description = _INVALID_XML_CHARACTERS.sub("", description)
    if record.get("status") == "reversed" and not record.get("is_reversal"):
        description = f"Later reversed — {description}"
    return " ".join(description.split())


def _safe_text(value: str) -> str:
    return _INVALID_XML_CHARACTERS.sub("", value)


def _amount(record: dict[str, Any]) -> str:
    amount = record.get("amount_minor")
    currency = record.get("currency_code")
    if not isinstance(currency, str):
        raise ValueError("Financial report row is missing its currency.")
    return format_money_minor(amount, currency)


def _summary_currencies(data: dict[str, Any]) -> list[dict[str, Any]]:
    currencies = data.get("currencies")
    if not isinstance(currencies, list) or not all(isinstance(item, dict) for item in currencies):
        raise ValueError("Financial report summary is unavailable.")
    return currencies


def _records(data: dict[str, Any]) -> list[dict[str, Any]]:
    records = data.get("records")
    if not isinstance(records, list) or not all(isinstance(item, dict) for item in records):
        raise ValueError("Financial report activity is unavailable.")
    return sorted(
        records,
        key=lambda item: (
            str(item.get("occurred_at", "")),
            str(item.get("record_id", "")),
        ),
    )


def split_report_message(text: str, max_characters: int = _MAX_MESSAGE_LENGTH) -> list[str]:
    chunks: list[str] = []
    current = ""
    for line in text.splitlines():
        if len(line) > max_characters:
            if current:
                chunks.append(current)
                current = ""
            chunks.extend(
                line[offset : offset + max_characters]
                for offset in range(0, len(line), max_characters)
            )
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


def format_activity_report(data: dict[str, Any], title: str) -> str:
    records = _records(data)
    currencies = _summary_currencies(data)
    from_date = data.get("from_date", "")
    through_date = data.get("through_date", "")
    timezone = data.get("timezone", "UTC")
    if not isinstance(timezone, str):
        timezone = "UTC"

    lines = [
        f"📊 Financial Report — {title}",
        f"Period: {from_date} to {through_date} ({timezone})",
        "",
    ]
    if records:
        for record in records:
            icon, _ = _record_type(record)
            lines.append(
                f"{_date_label(record.get('date'))} - {icon} {_amount(record)} - "
                f"{_description(record)}"
            )
    else:
        lines.append("No financial activity was recorded in this period.")

    accounts = data.get("accounts")
    if isinstance(accounts, list) and accounts:
        lines.extend(["", "Closing Balances by Account"])
        for account in accounts:
            if not isinstance(account, dict):
                raise ValueError("Financial report contains an invalid account.")
            name = account.get("name")
            currency = account.get("currency_code")
            if not isinstance(name, str) or not isinstance(currency, str):
                raise ValueError("Financial report contains an invalid account.")
            lines.append(
                f"{_safe_text(name)}: {format_money_minor(account.get('closing_balance_minor', 0), currency)}"
            )

    for summary in currencies:
        currency = summary.get("currency_code")
        if not isinstance(currency, str):
            raise ValueError("Financial report summary is missing its currency.")
        lines.extend(
            [
                "",
                f"Financial Summary — {currency}",
                f"🟩 Total Income: {format_money_minor(summary.get('income_minor', 0), currency)}",
                f"🟥 Total Expenses: {format_money_minor(summary.get('expense_minor', 0), currency)}",
                f"🟧 Debt Received: {format_money_minor(summary.get('debt_received_minor', 0), currency)}",
                f"🟦 Credit Given: {format_money_minor(summary.get('credit_given_minor', 0), currency)}",
                "",
                "Repayments & Settlements",
                f"Debt Repaid: {format_money_minor(summary.get('debt_repaid_minor', 0), currency)}",
                f"Credit Received Back: {format_money_minor(summary.get('credit_collected_minor', 0), currency)}",
                f"Outstanding Debt: {format_money_minor(summary.get('outstanding_debt_minor', 0), currency)}",
                f"Outstanding Credit: {format_money_minor(summary.get('outstanding_credit_minor', 0), currency)}",
                f"Net Cash Flow: {format_money_minor(summary.get('net_cash_flow_minor', 0), currency)}",
                f"Net Closing Balance: {format_money_minor(summary.get('closing_balance_minor', 0), currency)}",
            ]
        )
    return "\n".join(lines)


def _pdf_font() -> str:
    from reportlab.pdfbase import pdfmetrics
    from reportlab.pdfbase.ttfonts import TTFont

    with _PDF_FONT_LOCK:
        if "SpudNoto" in pdfmetrics.getRegisteredFontNames():
            return "SpudNoto"
        path = next((candidate for candidate in _PDF_FONT_PATHS if candidate.is_file()), None)
        if path is None:
            raise RuntimeError(
                "A Bengali-capable font is required to generate the Taka PDF report."
            )
        pdfmetrics.registerFont(TTFont("SpudNoto", str(path)))
    return "SpudNoto"


def _report_title(month_label: str) -> str:
    return f"Spud Finance Report — {month_label}"


def generate_pdf_report(data: dict[str, Any], month_label: str) -> bytes:
    from reportlab.lib import colors
    from reportlab.lib.enums import TA_LEFT, TA_RIGHT
    from reportlab.lib.pagesizes import A4, landscape
    from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
    from reportlab.lib.units import mm
    from reportlab.platypus import (
        HRFlowable,
        Paragraph,
        SimpleDocTemplate,
        Spacer,
        Table,
        TableStyle,
    )

    font_name = _pdf_font()
    buffer = BytesIO()
    document = SimpleDocTemplate(
        buffer,
        pagesize=landscape(A4),
        rightMargin=13 * mm,
        leftMargin=13 * mm,
        topMargin=16 * mm,
        bottomMargin=16 * mm,
        title=_report_title(month_label),
        author="Spud Finance Tracker",
    )
    styles = getSampleStyleSheet()
    title_style = ParagraphStyle(
        "SpudReportTitle",
        parent=styles["Title"],
        fontName=font_name,
        fontSize=18,
        leading=23,
        textColor=colors.HexColor("#18324B"),
        alignment=TA_LEFT,
        spaceAfter=5,
    )
    body_style = ParagraphStyle(
        "SpudReportBody",
        parent=styles["BodyText"],
        fontName=font_name,
        fontSize=8,
        leading=11,
    )
    table_header_style = ParagraphStyle(
        "SpudTableHeader",
        parent=body_style,
        fontSize=7.5,
        leading=9,
        textColor=colors.white,
    )
    amount_style = ParagraphStyle(
        "SpudAmount",
        parent=body_style,
        alignment=TA_RIGHT,
    )
    from_date = data.get("from_date", "")
    through_date = data.get("through_date", "")
    timezone = data.get("timezone", "UTC")
    story: list[Any] = [
        Paragraph(escape(_report_title(month_label)), title_style),
        Paragraph(
            f"Reporting period: {escape(str(from_date))} to "
            f"{escape(str(through_date))} ({escape(str(timezone))})",
            body_style,
        ),
        Spacer(1, 5 * mm),
        HRFlowable(width="100%", thickness=1, color=colors.HexColor("#CBD5E1")),
        Spacer(1, 4 * mm),
        Paragraph("Financial summary", ParagraphStyle(
            "SpudSummaryHeading", parent=body_style, fontSize=12, leading=15,
            textColor=colors.HexColor("#18324B"),
        )),
        Spacer(1, 2 * mm),
    ]

    currencies = _summary_currencies(data)
    if currencies:
        for summary in currencies:
            currency = summary.get("currency_code")
            if not isinstance(currency, str):
                raise ValueError("Financial report summary is missing its currency.")
            story.append(Paragraph(f"<b>{escape(currency)}</b>", body_style))
            summary_rows = []
            for label, key in (
                ("Total income", "income_minor"),
                ("Total expenses", "expense_minor"),
                ("Debt received", "debt_received_minor"),
                ("Credit given", "credit_given_minor"),
                ("Debt repayments", "debt_repaid_minor"),
                ("Credit repayments", "credit_collected_minor"),
                ("Net cash flow", "net_cash_flow_minor"),
                ("Net closing balance", "closing_balance_minor"),
                ("Outstanding debt", "outstanding_debt_minor"),
                ("Outstanding credit", "outstanding_credit_minor"),
            ):
                summary_rows.append([
                    Paragraph(escape(label), body_style),
                    Paragraph(escape(format_money_minor(summary.get(key, 0), currency)), amount_style),
                ])
            summary_table = Table(summary_rows, colWidths=[60 * mm, 43 * mm], hAlign="LEFT")
            summary_table.setStyle(TableStyle([
                ("VALIGN", (0, 0), (-1, -1), "TOP"),
                ("LINEBELOW", (0, 0), (-1, -1), 0.25, colors.HexColor("#E2E8F0")),
                ("LEFTPADDING", (0, 0), (-1, -1), 4),
                ("RIGHTPADDING", (0, 0), (-1, -1), 4),
                ("TOPPADDING", (0, 0), (-1, -1), 3),
                ("BOTTOMPADDING", (0, 0), (-1, -1), 3),
            ]))
            story.extend([summary_table, Spacer(1, 3 * mm)])

    accounts = data.get("accounts", [])
    if accounts:
        story.append(Paragraph("Closing balances by account", body_style))
        for account in accounts:
            if not isinstance(account, dict):
                raise ValueError("Financial report contains an invalid account.")
            name = account.get("name")
            currency = account.get("currency_code")
            if not isinstance(name, str) or not isinstance(currency, str):
                raise ValueError("Financial report contains an invalid account.")
            story.append(Paragraph(
                f"{escape(_safe_text(name))} — {escape(format_money_minor(account.get('closing_balance_minor', 0), currency))}",
                body_style,
            ))
        story.append(Spacer(1, 4 * mm))

    story.extend([
        Paragraph("Complete transaction history", ParagraphStyle(
            "SpudHistoryHeading", parent=body_style, fontSize=12, leading=15,
            textColor=colors.HexColor("#18324B"),
        )),
        Spacer(1, 2 * mm),
    ])
    records = _records(data)
    if not records:
        story.append(Paragraph("No financial activity was recorded for this month.", body_style))
    else:
        headers = ["Date", "Type", "Category", "Description", "Financial account", "Amount"]
        rows = [[Paragraph(escape(header), table_header_style) for header in headers]]
        for record in records:
            _, label = _record_type(record)
            category = record.get("category") or label
            account_name = record.get("account_name") or "No account"
            currency = record.get("currency_code")
            if not isinstance(category, str) or not isinstance(account_name, str) or not isinstance(currency, str):
                raise ValueError("Financial report contains an invalid transaction.")
            rows.append([
                Paragraph(escape(_date_label(record.get("date"), include_year=True)), body_style),
                Paragraph(escape(label), body_style),
                Paragraph(escape(_safe_text(category)), body_style),
                Paragraph(escape(_description(record)), body_style),
                Paragraph(escape(_safe_text(account_name)), body_style),
                Paragraph(escape(_amount(record)), amount_style),
            ])
        table = Table(
            rows,
            colWidths=[25 * mm, 29 * mm, 30 * mm, 65 * mm, 43 * mm, 29 * mm],
            repeatRows=1,
            splitByRow=1,
            hAlign="LEFT",
        )
        table.setStyle(TableStyle([
            ("BACKGROUND", (0, 0), (-1, 0), colors.HexColor("#18324B")),
            ("TEXTCOLOR", (0, 0), (-1, 0), colors.white),
            ("GRID", (0, 0), (-1, -1), 0.35, colors.HexColor("#CBD5E1")),
            ("ROWBACKGROUNDS", (0, 1), (-1, -1), [colors.white, colors.HexColor("#F8FAFC")]),
            ("VALIGN", (0, 0), (-1, -1), "TOP"),
            ("LEFTPADDING", (0, 0), (-1, -1), 4),
            ("RIGHTPADDING", (0, 0), (-1, -1), 4),
            ("TOPPADDING", (0, 0), (-1, -1), 4),
            ("BOTTOMPADDING", (0, 0), (-1, -1), 4),
        ]))
        story.append(table)

    def add_page_number(canvas: Any, _document: Any) -> None:
        canvas.saveState()
        canvas.setFont(font_name, 8)
        canvas.setFillColor(colors.HexColor("#64748B"))
        canvas.drawRightString(
            landscape(A4)[0] - 13 * mm,
            8 * mm,
            f"Page {canvas.getPageNumber()}",
        )
        canvas.restoreState()

    document.build(story, onFirstPage=add_page_number, onLaterPages=add_page_number)
    return buffer.getvalue()


def _excel_currency_format(currency: str) -> str:
    digits = _minor_units(currency)
    decimals = "." + ("0" * digits) if digits else ""
    pattern = f"#{','}##0{decimals}"
    if currency == "BDT":
        return f'"৳"{pattern};[Red]-"৳"{pattern}'
    return f'"{currency} "{pattern};[Red]-"{currency} "{pattern}'


def _excel_amount(value: Any, currency: str) -> float:
    minor = _as_integer(value, "amount")
    return float(Decimal(minor) / (10**_minor_units(currency)))


def _settlement_reference(record: dict[str, Any], currency: str) -> str:
    parts: list[str] = []
    if record.get("kind") == "debt_event" and isinstance(record.get("record_id"), str):
        parts.append(f"Event ID: {record['record_id']}")
    related_id = record.get("related_id")
    related = record.get("related_transaction_ids")
    if isinstance(related_id, str) and related_id:
        parts.append(f"Related record: {related_id}")
    if isinstance(related, list):
        ids = [value for value in related if isinstance(value, str)]
        if ids:
            parts.append("Transaction refs: " + ", ".join(ids))
    for key, label in (
        ("interest_minor", "interest"),
        ("fees_minor", "fees"),
        ("balance_after_minor", "balance after"),
    ):
        value = record.get(key)
        if value is not None:
            parts.append(f"{label}: {format_money_minor(value, currency)}")
    return "; ".join(parts)


def _transaction_id(record: dict[str, Any]) -> str:
    record_id = record.get("record_id")
    if not isinstance(record_id, str):
        raise ValueError("Financial report row is missing its ID.")
    if record.get("kind") == "debt_event":
        related = record.get("related_transaction_ids")
        if isinstance(related, list) and related and isinstance(related[0], str):
            return related[0]
    return record_id


def generate_excel_report(data: dict[str, Any], month_label: str) -> bytes:
    from io import BytesIO

    from openpyxl import Workbook
    from openpyxl.styles import Alignment, Font, PatternFill
    from openpyxl.utils import get_column_letter

    workbook = Workbook()
    overview = workbook.active
    overview.title = "Overview"
    transactions_sheet = workbook.create_sheet("Transactions")
    header_fill = PatternFill(fill_type="solid", fgColor="18324B")
    header_font = Font(color="FFFFFF", bold=True)
    title_font = Font(size=16, bold=True, color="18324B")

    overview["A1"] = "Spud Finance Tracker — Financial Report"
    overview["A1"].font = title_font
    overview["A2"] = "Reporting month"
    overview["B2"] = month_label
    overview["A3"] = "Reporting period"
    overview["B3"] = f"{data.get('from_date', '')} to {data.get('through_date', '')}"
    overview["A4"] = "Timezone"
    overview["B4"] = data.get("timezone", "UTC")
    headers = [
        "Currency",
        "Total income",
        "Total expenses",
        "Debt received",
        "Credit given",
        "Debt repayments",
        "Credit repayments",
        "Net cash flow",
        "Closing balance",
    ]
    header_row = 6
    for column, header in enumerate(headers, 1):
        cell = overview.cell(header_row, column, header)
        cell.fill = header_fill
        cell.font = header_font
        cell.alignment = Alignment(horizontal="center")

    currencies = _summary_currencies(data)
    for row_index, summary in enumerate(currencies, header_row + 1):
        currency = summary.get("currency_code")
        if not isinstance(currency, str):
            raise ValueError("Financial report summary is missing its currency.")
        overview.cell(row_index, 1, currency)
        for column, key in enumerate(
            (
                "income_minor",
                "expense_minor",
                "debt_received_minor",
                "credit_given_minor",
                "debt_repaid_minor",
                "credit_collected_minor",
                "net_cash_flow_minor",
                "closing_balance_minor",
            ),
            2,
        ):
            cell = overview.cell(
                row_index,
                column,
                _excel_amount(summary.get(key, 0), currency),
            )
            cell.number_format = _excel_currency_format(currency)

    account_title_row = header_row + max(1, len(currencies)) + 3
    overview.cell(account_title_row, 1, "Closing balances by account").font = Font(bold=True)
    accounts = data.get("accounts", [])
    if not isinstance(accounts, list) or not all(isinstance(account, dict) for account in accounts):
        raise ValueError("Financial report contains an invalid account list.")
    for index, account in enumerate(accounts, account_title_row + 1):
        name = account.get("name")
        currency = account.get("currency_code")
        if not isinstance(name, str) or not isinstance(currency, str):
            raise ValueError("Financial report contains an invalid account.")
        overview.cell(index, 1, _safe_text(name))
        overview.cell(index, 2, currency)
        amount = overview.cell(index, 3, _excel_amount(account.get("closing_balance_minor", 0), currency))
        amount.number_format = _excel_currency_format(currency)

    transaction_headers = [
        "Transaction ID",
        "Date",
        "Transaction type",
        "Category",
        "Description",
        "Financial account",
        "Amount",
        "Currency",
        "Settlement/reference information",
    ]
    for column, header in enumerate(transaction_headers, 1):
        cell = transactions_sheet.cell(1, column, header)
        cell.fill = header_fill
        cell.font = header_font
        cell.alignment = Alignment(horizontal="center", wrap_text=True)
    for row_index, record in enumerate(_records(data), 2):
        _, label = _record_type(record)
        category = record.get("category") or label
        account_name = record.get("account_name") or "No account"
        currency = record.get("currency_code")
        if (
            not isinstance(category, str)
            or not isinstance(account_name, str)
            or not isinstance(currency, str)
        ):
            raise ValueError("Financial report contains an invalid transaction.")
        date_value = record.get("date")
        if not isinstance(date_value, str):
            raise ValueError("Financial report row is missing its date.")
        local_date = date.fromisoformat(date_value[:10])
        values = [
            _transaction_id(record),
            local_date,
            label,
            _safe_text(category),
            _description(record),
            _safe_text(account_name),
            _excel_amount(record.get("amount_minor"), currency),
            currency,
            _settlement_reference(record, currency),
        ]
        for column, value in enumerate(values, 1):
            transactions_sheet.cell(row_index, column, value)
        transactions_sheet.cell(row_index, 2).number_format = "dd mmm yyyy"
        transactions_sheet.cell(row_index, 7).number_format = _excel_currency_format(currency)

    transactions_sheet.freeze_panes = "A2"
    transactions_sheet.auto_filter.ref = (
        f"A1:I{max(1, transactions_sheet.max_row)}"
    )
    widths = [38, 17, 26, 24, 48, 28, 18, 12, 56]
    for column, width in enumerate(widths, 1):
        transactions_sheet.column_dimensions[get_column_letter(column)].width = width
    for column, width in enumerate([32, 22, 20, 20, 20, 20, 20, 20, 20], 1):
        overview.column_dimensions[get_column_letter(column)].width = width

    output = BytesIO()
    workbook.save(output)
    workbook.close()
    return output.getvalue()
