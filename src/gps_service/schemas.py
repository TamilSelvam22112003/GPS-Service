"""Validated request and response schemas for the fleet API."""
import re
from datetime import datetime, timezone
from typing import Literal
from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

class RegisterRequest(BaseModel):
    email: str = Field(min_length=5, max_length=254)
    password: str = Field(min_length=12, max_length=128)
    @field_validator("email")
    @classmethod
    def normalize_email(cls, value: str) -> str:
        value = value.strip().lower()
        if not re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", value):
            raise ValueError("Enter a valid email address")
        return value

class LoginRequest(RegisterRequest):
    password: str = Field(min_length=1, max_length=128)

class UserResponse(BaseModel):
    id: str
    email: str
    created_at: datetime

class TokenResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    expires_in: int
    user: UserResponse

class DeviceCreate(BaseModel):
    name: str = Field(min_length=1, max_length=80)
    imei: str = Field(min_length=8, max_length=20)
    protocol: Literal["gt06", "generic"] = "gt06"
    @field_validator("name")
    @classmethod
    def clean_name(cls, value: str) -> str:
        return value.strip()
    @field_validator("imei")
    @classmethod
    def validate_imei(cls, value: str) -> str:
        value = value.strip()
        if not value.isdigit():
            raise ValueError("IMEI must contain digits only")
        return value

class DeviceResponse(BaseModel):
    id: str
    name: str
    imei: str
    protocol: str
    status: str
    last_seen: datetime | None = None
    created_at: datetime

class DeviceCreatedResponse(DeviceResponse):
    device_token: str

class LocationIn(BaseModel):
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)
    speed_kph: float | None = Field(default=None, ge=0, le=500)
    heading_degrees: float | None = Field(default=None, ge=0, lt=360)
    altitude_m: float | None = Field(default=None, ge=-1000, le=100000)
    accuracy_m: float | None = Field(default=None, ge=0, le=100000)
    recorded_at: datetime = Field(default_factory=lambda: datetime.now(timezone.utc))
    @field_validator("recorded_at")
    @classmethod
    def require_timezone(cls, value: datetime) -> datetime:
        if value.tzinfo is None or value.utcoffset() is None:
            raise ValueError("recorded_at must include a timezone")
        return value.astimezone(timezone.utc)

class LocationResponse(BaseModel):
    device_id: str
    latitude: float
    longitude: float
    speed_kph: float | None = None
    heading_degrees: float | None = None
    altitude_m: float | None = None
    accuracy_m: float | None = None
    recorded_at: datetime
    received_at: datetime

class CommandCreate(BaseModel):
    command_type: Literal["request_location", "set_reporting_interval"]
    reporting_interval_seconds: int | None = Field(default=None, ge=10, le=86400)
    @model_validator(mode="after")
    def validate_command_payload(self):
        if self.command_type == "set_reporting_interval" and self.reporting_interval_seconds is None:
            raise ValueError("reporting_interval_seconds is required")
        if self.command_type == "request_location" and self.reporting_interval_seconds is not None:
            raise ValueError("reporting_interval_seconds is not valid for request_location")
        return self

class CommandResult(BaseModel):
    status: Literal["acknowledged", "failed"]
    message: str | None = Field(default=None, max_length=500)

class CommandResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)
    id: str
    device_id: str
    command_type: str
    payload: dict
    status: str
    created_at: datetime
    delivered_at: datetime | None = None
    completed_at: datetime | None = None
    result_message: str | None = None
