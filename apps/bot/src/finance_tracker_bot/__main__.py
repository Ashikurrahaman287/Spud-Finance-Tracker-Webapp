import asyncio
import logging

from aiogram import Bot, Dispatcher
from aiogram.exceptions import TelegramAPIError, TelegramNetworkError
from aiogram.fsm.storage.memory import MemoryStorage

from .config import Settings
from .routers.auth import router as auth_router
from .routers.debt_credit import router as debt_credit_router
from .routers.health import BOT_COMMANDS, router
from .services.api_client import BackendApiClient
from .services.supabase_auth import SupabaseAuthClient


def create_dispatcher(
    api: BackendApiClient,
    auth: SupabaseAuthClient | None = None,
) -> Dispatcher:
    dispatcher = Dispatcher(storage=MemoryStorage())
    dispatcher["api"] = api
    if auth is not None:
        dispatcher["auth"] = auth
    dispatcher.include_router(auth_router)
    dispatcher.include_router(router)
    dispatcher.include_router(debt_credit_router)
    return dispatcher


async def register_bot_commands(bot: Bot, logger: logging.Logger) -> None:
    try:
        await bot.set_my_commands(BOT_COMMANDS)
    except TelegramNetworkError:
        logger.warning(
            "Could not register bot commands because Telegram is unreachable; starting polling anyway",
            exc_info=True,
        )


async def start_polling_with_retry(dispatcher: Dispatcher, bot: Bot, logger: logging.Logger) -> None:
    retry_delay = 5
    while True:
        try:
            await dispatcher.start_polling(
                bot,
                allowed_updates=dispatcher.resolve_used_update_types(),
                close_bot_session=False,
            )
            return
        except TelegramNetworkError:
            logger.exception(
                "Telegram polling is unavailable; retrying in %s seconds",
                retry_delay,
            )
            await asyncio.sleep(retry_delay)
            retry_delay = min(retry_delay * 2, 60)


async def run() -> None:
    settings = Settings()
    logging.basicConfig(level=settings.log_level, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logger = logging.getLogger(__name__)

    bot = Bot(token=settings.telegram_bot_token)
    api = BackendApiClient(
        str(settings.backend_api_base_url),
        settings.bot_internal_api_secret,
        settings.request_timeout_seconds,
    )
    auth = SupabaseAuthClient(
        str(settings.supabase_url),
        settings.supabase_publishable_key,
        settings.request_timeout_seconds,
    )
    dispatcher = create_dispatcher(api, auth)

    try:
        backend_ready = await api.health()
        logger.info("Bot startup complete; backend health=%s", "reachable" if backend_ready else "unreachable")
        await register_bot_commands(bot, logger)
        await start_polling_with_retry(dispatcher, bot, logger)
    except TelegramAPIError:
        logger.exception("Telegram polling stopped due to a Telegram API error")
    finally:
        await auth.close()
        await api.close()
        await bot.session.close()
        logger.info("Finance Tracker bot stopped")


def main() -> None:
    asyncio.run(run())


if __name__ == "__main__":
    main()
