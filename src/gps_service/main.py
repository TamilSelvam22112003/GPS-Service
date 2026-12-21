"""GPS Service API and asynchronous GT06 TCP gateway."""
import asyncio
import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware

from gps_service.api import router as platform_router
from gps_service.config import settings
from gps_service.protocol.gt06 import (
    GT06ProtocolError,
    build_login_ack,
    decode_login_imei,
    parse_frame,
)
from gps_service.storage import PlatformStore

logging.basicConfig(level=settings.log_level)
logger = logging.getLogger("gps_service")
_active_connections = 0


async def handle_tracker(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    global _active_connections
    if _active_connections >= settings.max_tracker_connections:
        writer.close()
        await writer.wait_closed()
        return

    _active_connections += 1
    peer = writer.get_extra_info("peername")
    try:
        while not reader.at_eof():
            try:
                prefix = await asyncio.wait_for(
                    reader.readexactly(2), settings.read_timeout_seconds
                )
                if prefix == b"\x78\x78":
                    rest = await reader.readexactly(1)
                    frame_length = rest[0] + 2
                    header = prefix + rest
                elif prefix == b"\x79\x79":
                    rest = await reader.readexactly(2)
                    frame_length = int.from_bytes(rest, "big") + 2
                    header = prefix + rest
                else:
                    raise GT06ProtocolError("invalid start marker")

                if frame_length > settings.max_frame_bytes - len(header):
                    raise GT06ProtocolError("frame exceeds configured maximum")
                raw = header + await reader.readexactly(frame_length)
                frame = parse_frame(raw, settings.max_frame_bytes)

                if frame.protocol_number == 0x01:
                    imei = decode_login_imei(frame)
                    store = getattr(app.state, "platform_store", None)
                    registered = await store.get_device_by_imei(imei) if store else None
                    if registered is None:
                        logger.warning("Rejecting unprovisioned tracker login from %s", peer)
                        break
                    logger.info(
                        "GT06 login received from peer=%s device_id=%s imei_suffix=%s",
                        peer,
                        registered["id"],
                        imei[-4:],
                    )
                    writer.write(build_login_ack(frame))
                    await writer.drain()
                else:
                    # GPS, heartbeat and alarm variants require verified model-specific decoders.
                    logger.info(
                        "Unsupported GT06 protocol 0x%02x from %s",
                        frame.protocol_number,
                        peer,
                    )
            except asyncio.IncompleteReadError:
                break
            except (GT06ProtocolError, TimeoutError) as exc:
                logger.warning("Rejecting tracker stream from %s: %s", peer, exc)
                break
    finally:
        _active_connections -= 1
        writer.close()
        try:
            await writer.wait_closed()
        except (ConnectionError, asyncio.CancelledError):
            pass


@asynccontextmanager
async def lifespan(application: FastAPI):
    if not hasattr(application.state, "platform_store"):
        application.state.platform_store = None
    if settings.database_url:
        application.state.platform_store = await PlatformStore.connect(
            settings.database_url, settings.redis_url or None
        )
        logger.info("PostgreSQL/PostGIS and platform API initialized")

    tcp_server = await asyncio.start_server(
        handle_tracker,
        settings.gt06_host,
        settings.gt06_port,
        limit=settings.max_frame_bytes + 16,
        backlog=256,
    )
    logger.info("GT06 TCP gateway listening on %s:%s", settings.gt06_host, settings.gt06_port)
    try:
        async with tcp_server:
            yield
    finally:
        tcp_server.close()
        await tcp_server.wait_closed()
        if settings.database_url and application.state.platform_store is not None:
            await application.state.platform_store.close()


app = FastAPI(
    title="GPS Service Platform API",
    description=(
        "Tenant-aware GPS fleet API: accounts, device provisioning, location ingestion, "
        "GeoJSON map data, realtime events and a device command queue."
    ),
    version="0.2.0",
    lifespan=lifespan,
)
app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.allowed_origins,
    allow_credentials=False,
    allow_methods=["GET", "POST", "OPTIONS"],
    allow_headers=["Authorization", "Content-Type", "X-Device-Token"],
)
app.include_router(platform_router)


@app.get("/health", tags=["operations"])
async def health() -> dict[str, str | int]:
    return {
        "status": "ok",
        "service": "gps-service",
        "active_tracker_connections": _active_connections,
    }


@app.get("/ready", tags=["operations"])
async def ready() -> dict[str, str]:
    store = getattr(app.state, "platform_store", None)
    if store is None:
        return {
            "status": "degraded",
            "database": "not_configured",
            "realtime": "not_configured",
        }
    try:
        await store.check_ready()
    except Exception as exc:
        logger.warning("Readiness check failed: %s", exc)
        raise HTTPException(status_code=503, detail="Database or Redis is unavailable") from exc
    return {
        "status": "ready",
        "database": "ok",
        "realtime": "ok" if store.redis else "disabled",
    }
