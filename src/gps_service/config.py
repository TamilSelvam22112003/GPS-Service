"""Runtime configuration loaded from environment variables."""

from pydantic import Field
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_file_encoding="utf-8", extra="ignore")

    app_env: str = "development"
    log_level: str = "INFO"
    http_host: str = "0.0.0.0"
    http_port: int = Field(default=8000, ge=1, le=65535)
    gt06_host: str = "0.0.0.0"
    gt06_port: int = Field(default=5023, ge=1, le=65535)
    max_tracker_connections: int = Field(default=1000, ge=1, le=100000)
    max_frame_bytes: int = Field(default=1024, ge=16, le=65535)
    read_timeout_seconds: int = Field(default=90, ge=5, le=3600)


settings = Settings()
