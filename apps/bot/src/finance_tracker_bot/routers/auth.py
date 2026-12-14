import logging
import re
import time
from typing import Any

from aiogram import F, Router
from aiogram.filters import Command
from aiogram.fsm.context import FSMContext
from aiogram.fsm.state import State, StatesGroup
from aiogram.types import Message, User

from ..services.api_client import BackendApiClient, BackendApiError
from ..services.supabase_auth import (
    SupabaseAuthClient,
    SupabaseAuthError,
    SupabaseIdentity,
)
from .health import _require_private

router = Router(name="authentication")
logger = logging.getLogger(__name__)


class AuthFlow(StatesGroup):
    email = State()
    otp = State()


EMAIL_PATTERN = re.compile(r"^[^\s@]+@[^\s@]+\.[^\s@]+$")
OTP_PATTERN = re.compile(r"^\d{8}$")
PAIRING_TOKEN_PATTERN = re.compile(r"^[a-f0-9]{64}$", re.IGNORECASE)
OTP_ATTEMPT_LIMIT = 5
RESEND_COOLDOWN_SECONDS = 60
INVALID_PAIRING_TOKEN = "Pairing token is invalid, expired, or already used"


def normalize_email(value: str) -> str:
    return value.strip().lower()


def is_valid_email(value: str) -> bool:
    email = normalize_email(value)
    return len(email) <= 254 and EMAIL_PATTERN.fullmatch(email) is not None


def is_valid_otp(value: str) -> bool:
    return OTP_PATTERN.fullmatch(value.strip()) is not None


async def _pair_with_recovery(
    api: BackendApiClient,
    identity: SupabaseIdentity,
    token: str,
    telegram_user: User,
) -> dict[str, Any]:
    retry_status_code: int | None = None
    try:
        return await api.pair(
            token,
            telegram_user.id,
            telegram_user.username,
            telegram_user.first_name,
            telegram_user.last_name,
        )
    except BackendApiError as error:
        retry_status_code = error.status_code
        retryable = (
            retry_status_code is None
            or retry_status_code >= 500
            or (
                retry_status_code == 409
                and str(error) == INVALID_PAIRING_TOKEN
            )
        )
        if not retryable:
            raise

    logger.warning(
        "Telegram pairing request failed (HTTP %s); retrying once with a fresh token",
        retry_status_code or "unavailable",
    )
    pairing = await api.issue_pairing_token(identity.access_token)
    retry_token = pairing.get("token")
    if not isinstance(retry_token, str) or not PAIRING_TOKEN_PATTERN.fullmatch(retry_token):
        raise BackendApiError("Finance Tracker backend returned an invalid pairing response.")
    return await api.pair(
        retry_token,
        telegram_user.id,
        telegram_user.username,
        telegram_user.first_name,
        telegram_user.last_name,
    )


async def _answer_auth_error(message: Message, error: SupabaseAuthError) -> None:
    if error.kind == "rate_limited":
        await message.answer("Too many attempts. Please wait before trying again.")
    elif error.kind == "invalid_request":
        await message.answer("Enter a valid email address.")
    else:
        await message.answer("Authentication is temporarily unavailable. Please try again shortly.")


@router.message(Command("start", ignore_case=True))
async def start(
    message: Message,
    state: FSMContext,
    api: BackendApiClient,
) -> None:
    if not await _require_private(message):
        return

    await state.clear()
    try:
        status = await api.auth_status(message.from_user.id)
    except BackendApiError:
        await message.answer("Authentication is temporarily unavailable. Please try again shortly.")
        return

    if status.get("linked") is True:
        await message.answer(
            "Your Telegram account is already verified and linked. "
            "Use /help to see the available financial commands."
        )
        return

    await state.set_state(AuthFlow.email)
    await message.answer(
        "Welcome to Spud Finance Tracker!\n\n"
        "Please enter your email address to continue. "
        "We will send you a verification code."
    )


@router.message(Command("login", ignore_case=True))
async def login(message: Message, state: FSMContext) -> None:
    if not await _require_private(message):
        return

    await state.clear()
    await state.set_state(AuthFlow.email)
    await message.answer(
        "Please enter your email address to continue. "
        "We will send you a verification code."
    )


@router.message(AuthFlow.email, F.text)
async def receive_email(
    message: Message,
    state: FSMContext,
    auth: SupabaseAuthClient,
) -> None:
    email = normalize_email(message.text)
    if not is_valid_email(email):
        await message.answer("Enter a valid email address.")
        return

    try:
        await auth.request_otp(email)
    except SupabaseAuthError as error:
        await _answer_auth_error(message, error)
        return

    await state.update_data(
        email=email,
        requested_at=time.time(),
        attempts=0,
    )
    await state.set_state(AuthFlow.otp)
    await message.answer(
        "We've sent a verification code to your email. "
        "Please enter the code here to verify your account."
    )


@router.message(AuthFlow.otp, F.text)
async def receive_otp(
    message: Message,
    state: FSMContext,
    auth: SupabaseAuthClient,
    api: BackendApiClient,
) -> None:
    otp = message.text.strip()
    if not is_valid_otp(otp):
        await message.answer("Enter the eight-digit verification code from your email.")
        return

    data = await state.get_data()
    email = data.get("email")
    attempts = data.get("attempts", 0)
    if not isinstance(email, str) or not isinstance(attempts, int):
        await state.clear()
        await message.answer("Authentication expired. Use /login to start again.")
        return
    if attempts >= OTP_ATTEMPT_LIMIT:
        await state.clear()
        await message.answer("Too many attempts. Use /login to request a new code.")
        return

    await state.update_data(attempts=attempts + 1)
    try:
        identity = await auth.verify_otp(email, otp)
    except SupabaseAuthError as error:
        if error.kind == "invalid_code":
            await message.answer(
                "The verification code is invalid or expired. "
                "Please try again or request a new code."
            )
        else:
            await _answer_auth_error(message, error)
        return

    try:
        await auth.ensure_profile(identity.access_token)
    except SupabaseAuthError as error:
        logger.warning(
            "Telegram profile setup failed after OTP verification (%s)",
            error.kind,
        )
        await state.clear()
        await message.answer(
            "Your email was verified, but account linking did not finish. "
            "Use /login to request a fresh code."
        )
        return

    try:
        pairing = await api.issue_pairing_token(identity.access_token)
    except BackendApiError as error:
        logger.warning(
            "Telegram pairing-token request failed (HTTP %s)",
            error.status_code or "unavailable",
        )
        await state.clear()
        await message.answer(
            "Your email was verified, but account linking did not finish. "
            "Use /login to request a fresh code."
        )
        return

    token = pairing.get("token")
    if not isinstance(token, str) or not PAIRING_TOKEN_PATTERN.fullmatch(token):
        logger.warning("Telegram pairing-token response was invalid")
        await state.clear()
        await message.answer(
            "Your email was verified, but account linking did not finish. "
            "Use /login to request a fresh code."
        )
        return

    telegram_user = message.from_user
    try:
        result = await _pair_with_recovery(api, identity, token, telegram_user)
    except BackendApiError as error:
        logger.warning(
            "Telegram account pairing failed (HTTP %s)",
            error.status_code or "unavailable",
        )
        await state.clear()
        if error.status_code == 409:
            await message.answer(
                f"{error} Use /login to retry, or contact support if the account is already linked."
            )
        else:
            await message.answer(
                "Your email was verified, but account linking did not finish. "
                "Use /login to request a fresh code."
            )
        return

    if result.get("user_id") != identity.user_id:
        await state.clear()
        await message.answer("The authenticated account could not be linked safely. Please contact support.")
        return

    await state.clear()
    await message.answer(
        "Your account has been successfully verified and linked to Telegram. "
        "Use /help to see the available financial commands."
    )


@router.message(Command("resend", ignore_case=True), AuthFlow.otp)
async def resend(
    message: Message,
    state: FSMContext,
    auth: SupabaseAuthClient,
) -> None:
    data = await state.get_data()
    email = data.get("email")
    requested_at = data.get("requested_at")
    if not isinstance(email, str) or not isinstance(requested_at, (int, float)):
        await state.clear()
        await message.answer("Authentication expired. Use /login to start again.")
        return

    remaining = RESEND_COOLDOWN_SECONDS - (time.time() - requested_at)
    if remaining > 0:
        await message.answer(f"Please wait {int(remaining) + 1} seconds before requesting a new code.")
        return

    try:
        await auth.request_otp(email)
    except SupabaseAuthError as error:
        await _answer_auth_error(message, error)
        return

    await state.update_data(requested_at=time.time())
    await message.answer("A new verification code has been sent to your email.")


@router.message(Command("cancel", ignore_case=True), AuthFlow.email)
@router.message(Command("cancel", ignore_case=True), AuthFlow.otp)
async def cancel_authentication(message: Message, state: FSMContext) -> None:
    await state.clear()
    await message.answer("Authentication cancelled. Use /login to start again.")
