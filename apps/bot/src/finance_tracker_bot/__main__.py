import asyncio
import logging

from aiogram import Bot, Dispatcher
from aiogram.exceptions import TelegramAPIError

from .config import Settings
from .routers.health import BOT_COMMANDS, router
from .services.api_client import BackendApiClient


async def run() -> None:
    settings = Settings()
    logging.basicConfig(level=settings.log_level, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logger = logging.getLogger(__name__)

    bot = Bot(token=settings.telegram_bot_token)
    dispatcher = Dispatcher()
    dispatcher.include_router(router)
    api = BackendApiClient(
        str(settings.backend_api_base_url),
        settings.bot_internal_api_secret,
        settings.request_timeout_seconds,
    )

    try:
        backend_ready = await api.health()
        logger.info("Bot startup complete; backend health=%s", "reachable" if backend_ready else "unreachable")
        await bot.set_my_commands(BOT_COMMANDS)
        await dispatcher.start_polling(bot, allowed_updates=dispatcher.resolve_used_update_types())
    except TelegramAPIError:
        logger.exception("Telegram polling stopped due to a Telegram API error")
    finally:
        await api.close()
        await bot.session.close()
        logger.info("Finance Tracker bot stopped")


def main() -> None:
    asyncio.run(run())


if __name__ == "__main__":
    main()
