"""The service's settings, from its environment.

The admin password and the session secret are secrets: they are read
from the environment and never logged or echoed.
"""

from __future__ import annotations

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """The environment's names for the fields, so the compose file and
    the operator's shell use the names the design gives them."""

    model_config = SettingsConfigDict(case_sensitive=False)

    station_url: str = Field(default="http://127.0.0.1:9100", validation_alias="STATION_URL")
    admin_password: str = Field(validation_alias="STATION_ADMIN_PASSWORD")
    # Primary operator account. Additional accounts are configured separately.
    username: str = Field(default="admin", validation_alias="CONSOLE_USERNAME")
    observer_username: str = Field(default="observer", validation_alias="CONSOLE_OBSERVER_USERNAME")
    observer_password: str = Field(default="", validation_alias="CONSOLE_OBSERVER_PASSWORD")
    session_secret: str = Field(validation_alias="SESSION_SECRET")
    otlp_endpoint: str | None = Field(default=None, validation_alias="OTEL_EXPORTER_OTLP_ENDPOINT")
    service_name: str = Field(default="station-console", validation_alias="OTEL_SERVICE_NAME")
    database: str = Field(default=":memory:", validation_alias="CONSOLE_DATABASE")
    accounts: list[dict] = Field(default_factory=list, validation_alias="CONSOLE_ACCOUNTS")
    admin_totp: str = Field(default="", validation_alias="CONSOLE_ADMIN_TOTP")
    import_dir: str = Field(default="", validation_alias="CONSOLE_IMPORT_DIR")
    probes: dict[str, str] = Field(default_factory=dict, validation_alias="CONSOLE_AUDIO_PROBES")
    public_origins: dict[str, str] = Field(default_factory=dict, validation_alias="CONSOLE_PUBLIC_EDGES")
    poll_seconds: int = Field(default=30, ge=5, le=300, validation_alias="CONSOLE_POLL_SECONDS")
    failures: int = Field(default=2, ge=1, le=20, validation_alias="CONSOLE_FAILURES")
    silence_db: float = Field(default=-55, ge=-100, le=-10, validation_alias="CONSOLE_SILENCE_DB")
    webhook: str = Field(default="", validation_alias="CONSOLE_WEBHOOK")
    telegram_token: str = Field(default="", validation_alias="CONSOLE_TELEGRAM_TOKEN")
    telegram_chat: str = Field(default="", validation_alias="CONSOLE_TELEGRAM_CHAT")
    smtp_host: str = Field(default="", validation_alias="CONSOLE_SMTP_HOST")
    smtp_user: str = Field(default="", validation_alias="CONSOLE_SMTP_USER")
    smtp_password: str = Field(default="", validation_alias="CONSOLE_SMTP_PASSWORD")
    alert_to: str = Field(default="", validation_alias="CONSOLE_ALERT_TO")
    artwork_dir: str = Field(default="", validation_alias="CONSOLE_ARTWORK_DIR")
    mirrors: dict[str, str] = Field(default_factory=dict, validation_alias="CONSOLE_PLAYLIST_MIRRORS")
