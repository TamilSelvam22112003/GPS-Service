from datetime import datetime, timezone
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient
from pydantic import ValidationError

from gps_service.main import app
from gps_service.schemas import CommandCreate, LocationIn
from gps_service.security import (
    TokenError,
    create_access_token,
    decode_access_token,
    hash_device_token,
    hash_password,
    verify_password,
)


def test_password_hash_is_salted_and_verifiable():
    first = hash_password("correct-horse-battery-1")
    second = hash_password("correct-horse-battery-1")
    assert first != second
    assert verify_password("correct-horse-battery-1", first)
    assert not verify_password("wrong-password", first)


def test_access_token_round_trip_and_tamper_detection():
    token = create_access_token("user-123", "unit-test-secret", ttl_minutes=5)
    assert decode_access_token(token, "unit-test-secret")["sub"] == "user-123"
    with pytest.raises(TokenError):
        decode_access_token(token + "x", "unit-test-secret")
    with pytest.raises(TokenError):
        decode_access_token(token, "different-secret")


def test_expired_token_is_rejected():
    import base64
    import hashlib
    import hmac
    import json

    header = base64.urlsafe_b64encode(b'{"alg":"HS256","typ":"JWT"}').decode().rstrip("=")
    payload = base64.urlsafe_b64encode(
        json.dumps({"sub": "user-123", "exp": 1}).encode()
    ).decode().rstrip("=")
    signing_input = f"{header}.{payload}"
    signature = base64.urlsafe_b64encode(
        hmac.new(b"secret", signing_input.encode(), hashlib.sha256).digest()
    ).decode().rstrip("=")
    with pytest.raises(TokenError, match="expired"):
        decode_access_token(f"{signing_input}.{signature}", "secret")


def test_location_schema_validates_coordinates_and_timezone():
    with pytest.raises(ValidationError):
        LocationIn(latitude=91, longitude=0)
    with pytest.raises(ValidationError):
        LocationIn(latitude=0, longitude=0, recorded_at=datetime(2026, 1, 1))
    valid = LocationIn(
        latitude=12.9,
        longitude=77.6,
        recorded_at=datetime(2026, 12, 21, tzinfo=timezone.utc),
    )
    assert valid.latitude == 12.9


def test_command_schema_requires_interval_for_interval_command():
    with pytest.raises(ValidationError):
        CommandCreate(command_type="set_reporting_interval")
    valid = CommandCreate(
        command_type="set_reporting_interval", reporting_interval_seconds=60
    )
    assert valid.reporting_interval_seconds == 60


class FakeStore:
    def __init__(self):
        self.users = {}
        self.devices = {}

    async def create_user(self, email, password_hash_value):
        from gps_service.storage import DuplicateUserError

        if email in self.users:
            raise DuplicateUserError("duplicate")
        row = {
            "id": str(uuid4()),
            "email": email,
            "password_hash": password_hash_value,
            "created_at": datetime.now(timezone.utc),
        }
        self.users[email] = row
        return {key: value for key, value in row.items() if key != "password_hash"}

    async def get_user_by_email(self, email):
        return self.users.get(email)

    async def get_user_by_id(self, user_id):
        return next((user for user in self.users.values() if user["id"] == user_id), None)

    async def create_device(self, owner_id, name, imei, protocol, token_hash):
        from gps_service.storage import DuplicateDeviceError

        if any(
            device["imei"] == imei and device["owner_id"] == owner_id
            for device in self.devices.values()
        ):
            raise DuplicateDeviceError("duplicate")
        row = {
            "id": str(uuid4()),
            "owner_id": owner_id,
            "name": name,
            "imei": imei,
            "protocol": protocol,
            "status": "provisioned",
            "last_seen": None,
            "created_at": datetime.now(timezone.utc),
            "token_hash": token_hash,
        }
        self.devices[row["id"]] = row
        return {key: value for key, value in row.items() if key not in ("owner_id", "token_hash")}

    async def list_devices(self, owner_id):
        return [
            {key: value for key, value in device.items() if key not in ("owner_id", "token_hash")}
            for device in self.devices.values()
            if device["owner_id"] == owner_id
        ]


def test_account_and_device_provisioning_routes():
    fake_store = FakeStore()
    app.state.platform_store = fake_store
    try:
        with TestClient(app) as client:
            registration = client.post(
                "/api/v1/auth/register",
                json={
                    "email": "Operator@Example.com",
                    "password": "correct-horse-battery-1",
                },
            )
            assert registration.status_code == 201
            body = registration.json()
            assert body["user"]["email"] == "operator@example.com"
            token = body["access_token"]
            headers = {"Authorization": f"Bearer {token}"}

            identity = client.get("/api/v1/me", headers=headers)
            assert identity.status_code == 200
            assert identity.json()["id"] == body["user"]["id"]

            provision = client.post(
                "/api/v1/devices",
                headers=headers,
                json={
                    "name": "Test vehicle",
                    "imei": "123456789012345",
                    "protocol": "generic",
                },
            )
            assert provision.status_code == 201
            device = provision.json()
            assert device["device_token"]
            assert fake_store.devices[device["id"]]["token_hash"] == hash_device_token(
                device["device_token"]
            )
            assert "token_hash" not in device

            listing = client.get("/api/v1/devices", headers=headers)
            assert listing.status_code == 200
            assert len(listing.json()) == 1

            login = client.post(
                "/api/v1/auth/login",
                json={
                    "email": "operator@example.com",
                    "password": "correct-horse-battery-1",
                },
            )
            assert login.status_code == 200
            denied = client.get("/api/v1/me")
            assert denied.status_code == 401
    finally:
        app.state.platform_store = None
