import asyncio
import logging
from unittest.mock import AsyncMock

from aiogram.exceptions import TelegramNetworkError
from aiogram.methods import SetMyCommands

from finance_tracker_bot.routers.health import _format_money, _parse_amount
from finance_tracker_bot.__main__ import create_dispatcher, register_bot_commands


def test_parse_amount_and_description() -> None:
    assert _parse_amount("250 Lunch") == ("250", "Lunch")
    assert _parse_amount("12.50 Bus Cost") == ("12.50", "Bus Cost")


def test_parse_amount_rejects_invalid_values() -> None:
    assert _parse_amount("0 Lunch") is None
    assert _parse_amount("-25 Lunch") is None
    assert _parse_amount("250") is None
    assert _parse_amount("250.1234 Lunch") is None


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
