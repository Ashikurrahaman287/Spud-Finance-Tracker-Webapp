import asyncio
import logging

from aiogram import Bot, Dispatcher
from aiogram.exceptions import TelegramAPIError, TelegramNetworkError
from aiogram.fsm.storage.memory import MemoryStorage

from .config import Settings
from .routers.auth import router as auth_router
from .routers.debt_credit import router as debt_credit_router
from .routers.health import BOT_COMMANDS, router
from .routers.monthly_reports import router as monthly_reports_router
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
    dispatcher.include_router(monthly_reports_router)
    dispatcher.include_router(auth_router)
    dispatcher.include_router(router)
    dispatcher.include_router(debt_credit_router)
    return dispatcher


async def register_bot_commands(bot: Bot, logger: logging.Logger) -> None:
    try:
        await bot.set_my_commands(BOT_COMMANDS)
    except TelegramNetworkError as error:
        logger.warning(
            "Could not register bot commands because Telegram is unreachable (%s); starting polling anyway",
            type(error).__name__,
        )


async def start_polling_with_retry(dispatcher: Dispatcher, bot: Bot, logger: logging.Logger) -> None:
    retry_delay = 5
    while True:
        try:
            await dispatcher.start_polling(
                bot,
                allowed_updates=dispatcher.resolve_used_update_types(),
                close_bot_session=False,
                tasks_shutdown_timeout=20,
            )
            return
        except TelegramNetworkError as error:
            logger.warning(
                "Telegram polling is unavailable (%s); retrying in %s seconds",
                type(error).__name__,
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
        webhook = await bot.get_webhook_info()
        if webhook.url:
            logger.error(
                "Telegram webhook is active; disable the Serverless webhook before starting local polling"
            )
            return

        telegram_user = await bot.get_me()
        logger.info("Connected to Telegram as @%s", telegram_user.username or "unnamed bot")
        backend_ready = await api.health()
        logger.info("Bot startup complete; backend health=%s", "reachable" if backend_ready else "unreachable")
        await register_bot_commands(bot, logger)
        await start_polling_with_retry(dispatcher, bot, logger)
    except TelegramAPIError as error:
        logger.error(
            "Telegram polling stopped due to a Telegram API error (%s)",
            type(error).__name__,
        )
    finally:
        await auth.close()
        await api.close()
        await bot.session.close()
        logger.info("Finance Tracker bot stopped")


def main() -> None:
    asyncio.run(run())


if __name__ == "__main__":
    main()
