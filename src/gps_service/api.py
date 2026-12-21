"""User, device, telemetry, map, command and WebSocket API."""
import asyncio
import logging
from typing import Any

from fastapi import APIRouter, Depends, Header, HTTPException, Query, Request, WebSocket, WebSocketDisconnect

from gps_service.config import settings
from gps_service.schemas import (
    CommandCreate, CommandResponse, CommandResult, DeviceCreate, DeviceCreatedResponse,
    DeviceResponse, LocationIn, LocationResponse, LoginRequest, RegisterRequest,
    TokenResponse, UserResponse,
)
from gps_service.security import (
    TokenError, create_access_token, decode_access_token, hash_device_token,
    hash_password, new_device_token, verify_password,
)
from gps_service.storage import DuplicateDeviceError, DuplicateUserError, PlatformStore

logger = logging.getLogger("gps_service.api")
router = APIRouter(prefix="/api/v1")


def get_store(request: Request) -> PlatformStore:
    store = getattr(request.app.state, "platform_store", None)
    if store is None:
        raise HTTPException(status_code=503, detail="Platform database is not configured")
    return store


def _user_response(row: dict[str, Any]) -> UserResponse:
    return UserResponse(id=row["id"], email=row["email"], created_at=row["created_at"])


def _make_token(user: dict[str, Any]) -> TokenResponse:
    ttl = settings.access_token_ttl_minutes
    return TokenResponse(
        access_token=create_access_token(user["id"], settings.auth_secret, ttl),
        expires_in=ttl * 60, user=_user_response(user),
    )


async def current_user(
    authorization: str | None = Header(default=None),
    store: PlatformStore = Depends(get_store),
) -> dict[str, Any]:
    if not authorization or not authorization.lower().startswith("bearer "):
        raise HTTPException(status_code=401, detail="Bearer access token required")
    try:
        claims = decode_access_token(authorization[7:].strip(), settings.auth_secret)
        user = await store.get_user_by_id(claims["sub"])
    except (TokenError, ValueError):
        user = None
    if user is None:
        raise HTTPException(status_code=401, detail="Invalid or expired access token")
    return user


async def current_device(
    x_device_token: str | None = Header(default=None, alias="X-Device-Token"),
    store: PlatformStore = Depends(get_store),
) -> dict[str, Any]:
    if not x_device_token:
        raise HTTPException(status_code=401, detail="X-Device-Token header required")
    device = await store.get_device_by_token_hash(hash_device_token(x_device_token))
    if device is None:
        raise HTTPException(status_code=401, detail="Invalid or disabled device token")
    return device


@router.post("/auth/register", response_model=TokenResponse, status_code=201)
async def register(payload: RegisterRequest, store: PlatformStore = Depends(get_store)):
    try:
        user = await store.create_user(payload.email, hash_password(payload.password))
    except DuplicateUserError as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    return _make_token(user)


@router.post("/auth/login", response_model=TokenResponse)
async def login(payload: LoginRequest, store: PlatformStore = Depends(get_store)):
    user = await store.get_user_by_email(payload.email)
    if user is None or not verify_password(payload.password, user["password_hash"]):
        raise HTTPException(status_code=401, detail="Invalid email or password")
    return _make_token(user)


@router.get("/me", response_model=UserResponse)
async def me(user: dict[str, Any] = Depends(current_user)):
    return _user_response(user)


@router.post("/devices", response_model=DeviceCreatedResponse, status_code=201)
async def create_device(
    payload: DeviceCreate,
    user: dict[str, Any] = Depends(current_user),
    store: PlatformStore = Depends(get_store),
):
    token = new_device_token()
    try:
        row = await store.create_device(
            user["id"], payload.name, payload.imei, payload.protocol, hash_device_token(token)
        )
    except DuplicateDeviceError as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    return DeviceCreatedResponse(**row, device_token=token)


@router.get("/devices", response_model=list[DeviceResponse])
async def list_devices(
    user: dict[str, Any] = Depends(current_user),
    store: PlatformStore = Depends(get_store),
):
    return await store.list_devices(user["id"])


@router.post("/telemetry/locations", response_model=LocationResponse, status_code=201)
async def ingest_location(
    payload: LocationIn,
    device: dict[str, Any] = Depends(current_device),
    store: PlatformStore = Depends(get_store),
):
    return await store.ingest_location(device, payload.model_dump())


@router.get("/devices/{device_id}/location", response_model=LocationResponse)
async def latest_location(
    device_id: str,
    user: dict[str, Any] = Depends(current_user),
    store: PlatformStore = Depends(get_store),
):
    device = await store.get_device(user["id"], device_id)
    if device is None:
        raise HTTPException(status_code=404, detail="Device not found")
    location = await store.latest_location(user["id"], device_id)
    if location is None:
        raise HTTPException(status_code=404, detail="No location has been received")
    return location


@router.get("/devices/{device_id}/locations", response_model=list[LocationResponse])
async def location_history(
    device_id: str,
    limit: int = Query(default=100, ge=1, le=1000),
    user: dict[str, Any] = Depends(current_user),
    store: PlatformStore = Depends(get_store),
):
    if await store.get_device(user["id"], device_id) is None:
        raise HTTPException(status_code=404, detail="Device not found")
    return await store.location_history(user["id"], device_id, limit)


@router.get("/map/locations")
async def map_locations(
    user: dict[str, Any] = Depends(current_user),
    store: PlatformStore = Depends(get_store),
):
    """Return latest device positions as a GeoJSON FeatureCollection."""
    return await store.map_locations(user["id"])


@router.post("/devices/{device_id}/commands", response_model=CommandResponse, status_code=202)
async def create_command(
    device_id: str,
    payload: CommandCreate,
    user: dict[str, Any] = Depends(current_user),
    store: PlatformStore = Depends(get_store),
):
    if await store.get_device(user["id"], device_id) is None:
        raise HTTPException(status_code=404, detail="Device not found")
    command_payload = {}
    if payload.reporting_interval_seconds is not None:
        command_payload["reporting_interval_seconds"] = payload.reporting_interval_seconds
    result = await store.create_command(
        user["id"], device_id, payload.command_type, command_payload
    )
    if result is None:
        raise HTTPException(status_code=404, detail="Device not found")
    return result


@router.get("/devices/{device_id}/commands", response_model=list[CommandResponse])
async def list_commands(
    device_id: str,
    limit: int = Query(default=100, ge=1, le=500),
    user: dict[str, Any] = Depends(current_user),
    store: PlatformStore = Depends(get_store),
):
    if await store.get_device(user["id"], device_id) is None:
        raise HTTPException(status_code=404, detail="Device not found")
    return await store.list_commands(user["id"], device_id, limit)


@router.post("/device/commands/next")
async def claim_command(
    device: dict[str, Any] = Depends(current_device),
    store: PlatformStore = Depends(get_store),
):
    return {"command": await store.claim_next_command(device["id"])}


@router.post("/device/commands/{command_id}/result", status_code=204)
async def finish_command(
    command_id: str,
    payload: CommandResult,
    device: dict[str, Any] = Depends(current_device),
    store: PlatformStore = Depends(get_store),
):
    updated = await store.finish_command(
        device["id"], command_id, payload.status, payload.message
    )
    if not updated:
        raise HTTPException(status_code=404, detail="Delivered command not found")


@router.websocket("/ws")
async def location_stream(websocket: WebSocket):
    authorization = websocket.headers.get("authorization")
    if not authorization or not authorization.lower().startswith("bearer "):
        await websocket.close(code=4401, reason="Bearer token required")
        return
    try:
        claims = decode_access_token(authorization[7:].strip(), settings.auth_secret)
    except TokenError:
        await websocket.close(code=4401, reason="Invalid or expired token")
        return

    store: PlatformStore | None = getattr(websocket.app.state, "platform_store", None)
    if store is None or store.redis is None:
        await websocket.close(code=1013, reason="Realtime service unavailable")
        return
    if await store.get_user_by_id(claims["sub"]) is None:
        await websocket.close(code=4401, reason="Account no longer exists")
        return

    pubsub = store.redis.pubsub()
    channel = f"gps:tenant:{claims['sub']}"
    await pubsub.subscribe(channel)
    await websocket.accept()
    try:
        while True:
            message = await pubsub.get_message(ignore_subscribe_messages=True, timeout=1.0)
            if message and message.get("data"):
                await websocket.send_text(message["data"])
            else:
                await asyncio.sleep(0.1)
    except WebSocketDisconnect:
        pass
    except Exception:
        logger.exception("Location WebSocket failed")
        try:
            await websocket.close(code=1011, reason="Realtime stream failed")
        except Exception:
            pass
    finally:
        await pubsub.unsubscribe(channel)
        await pubsub.aclose()
