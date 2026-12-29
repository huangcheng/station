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
