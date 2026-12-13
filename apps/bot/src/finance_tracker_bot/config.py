from pydantic import AliasChoices, Field, HttpUrl
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    telegram_bot_token: str = Field(min_length=1)
    backend_api_base_url: HttpUrl
    bot_internal_api_secret: str = Field(min_length=32)
    supabase_url: HttpUrl
    supabase_publishable_key: str = Field(
        min_length=1,
        validation_alias=AliasChoices(
            "SUPABASE_PUBLISHABLE_KEY",
            "SUPABASE_ANON_KEY",
        ),
    )
    bot_environment: str = Field(default="development")
    log_level: str = Field(default="INFO")
    request_timeout_seconds: float = Field(default=10.0, gt=0)

    model_config = SettingsConfigDict(
        env_file=".env",
        extra="ignore",
        hide_input_in_errors=True,
    )
