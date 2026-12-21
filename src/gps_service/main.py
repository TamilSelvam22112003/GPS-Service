"""HTTP health endpoint and asynchronous GT06 TCP ingestion gateway."""

import asyncio
import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI

from gps_service.config import settings
from gps_service.protocol.gt06 import (
    GT06ProtocolError,
    build_login_ack,
    decode_login_imei,
    parse_frame,
)

logging.basicConfig(level=settings.log_level)
logger = logging.getLogger("gps_service")
_active_connections = 0


async def handle_tracker(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    global _active_connections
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
                    # TODO: authenticate IMEI against the provisioned device registry before ACK.
                    logger.info(
                        "GT06 login received from peer=%s imei_suffix=%s", peer, imei[-4:]
                    )
                    writer.write(build_login_ack(frame))
                    await writer.drain()
                else:
                    logger.info(
                        "Ignoring unsupported GT06 protocol 0x%02x from %s",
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
async def lifespan(_: FastAPI):
    server = await asyncio.start_server(
        handle_tracker,
        settings.gt06_host,
        settings.gt06_port,
        limit=settings.max_frame_bytes + 16,
        backlog=256,
    )
    logger.info("GT06 TCP gateway listening on %s:%s", settings.gt06_host, settings.gt06_port)
    async with server:
        yield
        server.close()
        await server.wait_closed()


app = FastAPI(title="GPS Service", version="0.1.0", lifespan=lifespan)


@app.get("/health", tags=["operations"])
async def health() -> dict[str, str | int]:
    return {
        "status": "ok",
        "service": "gps-service",
        "active_tracker_connections": _active_connections,
    }


@app.get("/ready", tags=["operations"])
async def ready() -> dict[str, str]:
    return {"status": "ready"}
