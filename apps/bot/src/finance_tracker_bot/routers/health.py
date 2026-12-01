from aiogram import Router
from aiogram.filters import Command
from aiogram.types import Message

router = Router(name="health")


@router.message(Command("start"))
async def start(message: Message) -> None:
    await message.answer(
        "Finance Tracker is under setup. Official account provisioning through this bot will be available in a later task."
    )


@router.message(Command("help"))
async def help_command(message: Message) -> None:
    await message.answer(
        "Available now: /start, /help, /settings, and /link. Financial commands and account setup are not enabled yet."
    )


@router.message(Command("settings"))
async def settings(message: Message) -> None:
    await message.answer("Account settings are available on the web application after an existing account is linked.")


@router.message(Command("link"))
async def link(message: Message) -> None:
    await message.answer("Open the official web application, sign in, and request a pairing token. Do not share account credentials in Telegram.")
