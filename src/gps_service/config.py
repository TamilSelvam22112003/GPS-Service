"""Runtime configuration loaded from environment variables."""
from pydantic import Field, model_validator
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
    database_url: str = ""
    redis_url: str = ""
    auth_secret: str = "development-only-change-this-secret"
    access_token_ttl_minutes: int = Field(default=60, ge=5, le=1440)
    cors_origins: str = "http://localhost:3000,http://localhost:5173"
    @model_validator(mode="after")
    def validate_production_secrets(self):
        if self.app_env.lower() == "production":
            if len(self.auth_secret) < 32 or "development-only" in self.auth_secret:
                raise ValueError("AUTH_SECRET must be a unique secret of at least 32 characters")
            if not self.database_url.startswith(("postgres://", "postgresql://")):
                raise ValueError("DATABASE_URL must point to PostgreSQL in production")
            if not self.redis_url.startswith(("redis://", "rediss://")):
                raise ValueError("REDIS_URL must point to Redis in production")
        return self
    @property
    def allowed_origins(self) -> list[str]:
        return [item.strip() for item in self.cors_origins.split(",") if item.strip()]

settings = Settings()
