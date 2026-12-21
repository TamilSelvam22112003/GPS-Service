"""PostgreSQL/PostGIS persistence and Redis live-update adapter."""
import json
import logging
import uuid
from pathlib import Path
from typing import Any

import asyncpg
from redis.asyncio import Redis
from redis.exceptions import RedisError

logger = logging.getLogger('gps_service.storage')


class DuplicateUserError(ValueError):
    """An account with the supplied email already exists."""

class DuplicateDeviceError(ValueError):
    """The IMEI is already assigned to this account."""

def _command_dict(row: asyncpg.Record | None) -> dict[str, Any] | None:
    if row is None:
        return None
    result = dict(row)
    payload = result.get("payload")
    if isinstance(payload, str):
        result["payload"] = json.loads(payload)
    return result

class PlatformStore:
    def __init__(self, pool: asyncpg.Pool, redis: Redis | None) -> None:
        self.pool = pool
        self.redis = redis

    @classmethod
    async def connect(cls, database_url: str, redis_url: str | None) -> "PlatformStore":
        pool = await asyncpg.create_pool(database_url, min_size=1, max_size=20, command_timeout=15)
        redis_client: Redis | None = None
        try:
            if redis_url:
                redis_client = Redis.from_url(redis_url, decode_responses=True)
                await redis_client.ping()
            store = cls(pool, redis_client)
            migration = Path(__file__).resolve().parents[2] / "migrations" / "001_platform.sql"
            await pool.execute(migration.read_text(encoding="utf-8"))
            return store
        except Exception:
            if redis_client is not None:
                await redis_client.aclose()
            await pool.close()
            raise

    async def close(self) -> None:
        if self.redis is not None:
            await self.redis.aclose()
        await self.pool.close()

    async def check_ready(self) -> None:
        await self.pool.fetchval("SELECT 1")
        if self.redis is not None:
            await self.redis.ping()

    async def create_user(self, email: str, password_hash: str) -> dict[str, Any]:
        try:
            row = await self.pool.fetchrow(
                """INSERT INTO users(id,email,password_hash) VALUES($1,$2,$3)
                   RETURNING id::text AS id,email,created_at""",
                uuid.uuid4(), email, password_hash,
            )
        except asyncpg.UniqueViolationError as exc:
            raise DuplicateUserError("An account with this email already exists") from exc
        return dict(row)

    async def get_user_by_email(self, email: str) -> dict[str, Any] | None:
        row = await self.pool.fetchrow(
            "SELECT id::text AS id,email,password_hash,created_at FROM users WHERE email=$1",
            email,
        )
        return dict(row) if row else None

    async def get_user_by_id(self, user_id: str) -> dict[str, Any] | None:
        row = await self.pool.fetchrow(
            "SELECT id::text AS id,email,created_at FROM users WHERE id=$1", uuid.UUID(user_id)
        )
        return dict(row) if row else None

    async def create_device(
        self, owner_id: str, name: str, imei: str, protocol: str, token_hash: str
    ) -> dict[str, Any]:
        try:
            row = await self.pool.fetchrow(
                """INSERT INTO devices(id,owner_id,name,imei,protocol,token_hash)
                   VALUES($1,$2,$3,$4,$5,$6)
                   RETURNING id::text AS id,name,imei,protocol,status,last_seen,created_at""",
                uuid.uuid4(), uuid.UUID(owner_id), name, imei, protocol, token_hash,
            )
        except asyncpg.UniqueViolationError as exc:
            raise DuplicateDeviceError("This IMEI is already registered to your account") from exc
        return dict(row)

    async def list_devices(self, owner_id: str) -> list[dict[str, Any]]:
        rows = await self.pool.fetch(
            """SELECT id::text AS id,name,imei,protocol,status,last_seen,created_at
               FROM devices WHERE owner_id=$1 ORDER BY created_at DESC""",
            uuid.UUID(owner_id),
        )
        return [dict(row) for row in rows]

    async def get_device(self, owner_id: str, device_id: str) -> dict[str, Any] | None:
        row = await self.pool.fetchrow(
            """SELECT id::text AS id,owner_id::text AS owner_id,name,imei,protocol,status,last_seen,created_at
               FROM devices WHERE owner_id=$1 AND id=$2""",
            uuid.UUID(owner_id), uuid.UUID(device_id),
        )
        return dict(row) if row else None

    async def get_device_by_imei(self, imei: str) -> dict[str, Any] | None:
        row = await self.pool.fetchrow(
            """SELECT id::text AS id,owner_id::text AS owner_id,name,imei,protocol,status
               FROM devices WHERE imei=$1 AND status <> 'disabled' ORDER BY created_at LIMIT 1""",
            imei,
        )
        return dict(row) if row else None

    async def get_device_by_token_hash(self, token_hash: str) -> dict[str, Any] | None:
        row = await self.pool.fetchrow(
            """SELECT id::text AS id,owner_id::text AS owner_id,name,protocol,status
               FROM devices WHERE token_hash=$1 AND status <> 'disabled'""",
            token_hash,
        )
        return dict(row) if row else None

    async def ingest_location(self, device: dict[str, Any], values: dict[str, Any]) -> dict[str, Any]:
        row = await self.pool.fetchrow(
            """INSERT INTO locations(
                 device_id,latitude,longitude,speed_kph,heading_degrees,altitude_m,accuracy_m,recorded_at,geom
               )
               VALUES($1,$2,$3,$4,$5,$6,$7,$8,ST_SetSRID(ST_MakePoint($3,$2),4326))
               RETURNING device_id::text AS device_id,latitude,longitude,speed_kph,
                         heading_degrees,altitude_m,accuracy_m,recorded_at,received_at""",
            uuid.UUID(device["id"]), values["latitude"], values["longitude"],
            values.get("speed_kph"), values.get("heading_degrees"), values.get("altitude_m"),
            values.get("accuracy_m"), values["recorded_at"],
        )
        await self.pool.execute(
            "UPDATE devices SET last_seen=NOW(),status='online' WHERE id=$1",
            uuid.UUID(device["id"]),
        )
        result = dict(row)
        if self.redis is not None:
            event = json.dumps({
                "type": "location.updated",
                "device_id": result["device_id"],
                "device_name": device["name"],
                "latitude": result["latitude"],
                "longitude": result["longitude"],
                "speed_kph": result["speed_kph"],
                "heading_degrees": result["heading_degrees"],
                "recorded_at": result["recorded_at"].isoformat(),
            })
            try:
                await self.redis.set(f"gps:device:{device['id']}:latest", event, ex=86400)
                await self.redis.publish(f"gps:tenant:{device['owner_id']}", event)
            except RedisError:
                logger.warning(
                    "Location persisted but Redis live update failed for device %s",
                    device["id"],
                    exc_info=True,
                )
        return result

    async def latest_location(self, owner_id: str, device_id: str) -> dict[str, Any] | None:
        row = await self.pool.fetchrow(
            """SELECT l.device_id::text AS device_id,l.latitude,l.longitude,l.speed_kph,
                      l.heading_degrees,l.altitude_m,l.accuracy_m,l.recorded_at,l.received_at
               FROM locations l JOIN devices d ON d.id=l.device_id
               WHERE d.owner_id=$1 AND d.id=$2 ORDER BY l.recorded_at DESC,l.id DESC LIMIT 1""",
            uuid.UUID(owner_id), uuid.UUID(device_id),
        )
        return dict(row) if row else None

    async def location_history(self, owner_id: str, device_id: str, limit: int) -> list[dict[str, Any]]:
        rows = await self.pool.fetch(
            """SELECT l.device_id::text AS device_id,l.latitude,l.longitude,l.speed_kph,
                      l.heading_degrees,l.altitude_m,l.accuracy_m,l.recorded_at,l.received_at
               FROM locations l JOIN devices d ON d.id=l.device_id
               WHERE d.owner_id=$1 AND d.id=$2
               ORDER BY l.recorded_at DESC,l.id DESC LIMIT $3""",
            uuid.UUID(owner_id), uuid.UUID(device_id), limit,
        )
        return [dict(row) for row in rows]

    async def map_locations(self, owner_id: str) -> dict[str, Any]:
        rows = await self.pool.fetch(
            """SELECT DISTINCT ON (d.id) d.id::text AS device_id,d.name,
                      l.latitude,l.longitude,l.speed_kph,l.heading_degrees,l.recorded_at,l.received_at
               FROM devices d JOIN locations l ON l.device_id=d.id
               WHERE d.owner_id=$1 AND d.status <> 'disabled'
               ORDER BY d.id,l.recorded_at DESC,l.id DESC""",
            uuid.UUID(owner_id),
        )
        features = []
        for row in rows:
            item = dict(row)
            features.append({
                "type": "Feature",
                "id": item["device_id"],
                "geometry": {"type": "Point", "coordinates": [item["longitude"], item["latitude"]]},
                "properties": {
                    "device_id": item["device_id"], "name": item["name"],
                    "speed_kph": item["speed_kph"], "heading_degrees": item["heading_degrees"],
                    "recorded_at": item["recorded_at"].isoformat(),
                    "received_at": item["received_at"].isoformat(),
                },
            })
        return {"type": "FeatureCollection", "features": features}

    async def create_command(
        self, owner_id: str, device_id: str, command_type: str, payload: dict[str, Any]
    ) -> dict[str, Any] | None:
        row = await self.pool.fetchrow(
            """INSERT INTO commands(id,device_id,owner_id,command_type,payload)
               SELECT $1,d.id,d.owner_id,$4,$5::jsonb FROM devices d
               WHERE d.owner_id=$2 AND d.id=$3
               RETURNING id::text AS id,device_id::text AS device_id,command_type,payload,
                         status,created_at,delivered_at,completed_at,result_message""",
            uuid.uuid4(), uuid.UUID(owner_id), uuid.UUID(device_id), command_type, json.dumps(payload),
        )
        return _command_dict(row)

    async def list_commands(self, owner_id: str, device_id: str, limit: int) -> list[dict[str, Any]]:
        rows = await self.pool.fetch(
            """SELECT id::text AS id,device_id::text AS device_id,command_type,payload,
                      status,created_at,delivered_at,completed_at,result_message
               FROM commands WHERE owner_id=$1 AND device_id=$2
               ORDER BY created_at DESC LIMIT $3""",
            uuid.UUID(owner_id), uuid.UUID(device_id), limit,
        )
        return [_command_dict(row) for row in rows]

    async def claim_next_command(self, device_id: str) -> dict[str, Any] | None:
        row = await self.pool.fetchrow(
            """UPDATE commands SET status='delivered',delivered_at=NOW()
               WHERE id=(SELECT id FROM commands WHERE device_id=$1 AND status='queued'
                         ORDER BY created_at FOR UPDATE SKIP LOCKED LIMIT 1)
               RETURNING id::text AS id,device_id::text AS device_id,command_type,payload,
                         status,created_at,delivered_at""",
            uuid.UUID(device_id),
        )
        return _command_dict(row)

    async def finish_command(
        self, device_id: str, command_id: str, status: str, message: str | None
    ) -> bool:
        result = await self.pool.execute(
            """UPDATE commands SET status=$3,completed_at=NOW(),result_message=$4
               WHERE id=$1 AND device_id=$2 AND status='delivered'""",
            uuid.UUID(command_id), uuid.UUID(device_id), status, message,
        )
        return result.endswith(" 1")
