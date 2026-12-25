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
    # The name an operator signs in with. One name, from the environment:
    # a password manager needs a username to fill a login, and the name is
    # checked beside the password. Not an account system.
    username: str = Field(default="admin", validation_alias="CONSOLE_USERNAME")
    session_secret: str = Field(validation_alias="SESSION_SECRET")
    otlp_endpoint: str | None = Field(default=None, validation_alias="OTEL_EXPORTER_OTLP_ENDPOINT")
    service_name: str = Field(default="station-console", validation_alias="OTEL_SERVICE_NAME")
