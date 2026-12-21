"""Real PostgreSQL/PostGIS and Redis integration tests for the platform store."""
import json
import os
import uuid
from datetime import UTC, datetime

import pytest

from gps_service.security import hash_device_token, new_device_token
from gps_service.storage import PlatformStore


@pytest.mark.asyncio
async def test_postgis_location_history_geojson_commands_and_redis_events():
    database_url = os.getenv("INTEGRATION_DATABASE_URL")
    redis_url = os.getenv("INTEGRATION_REDIS_URL")
    if not database_url or not redis_url:
        pytest.skip("Integration database and Redis URLs are not configured")

    store = await PlatformStore.connect(database_url, redis_url)
    owner_id = None
    pubsub = None
    try:
        user = await store.create_user(
            f"platform-{uuid.uuid4().hex}@integration.test",
            "test-password-hash",
        )
        owner_id = user["id"]
        device_token = new_device_token()
        imei = str(uuid.uuid4().int)[:15]
        created = await store.create_device(
            owner_id,
            "Integration vehicle",
            imei,
            "generic",
            hash_device_token(device_token),
        )
        device = await store.get_device_by_token_hash(hash_device_token(device_token))
        assert device is not None
        assert device["id"] == created["id"]
        assert (await store.get_device_by_imei(imei))["id"] == created["id"]

        channel = f"gps:tenant:{owner_id}"
        pubsub = store.redis.pubsub()
        await pubsub.subscribe(channel)

        recorded_at = datetime.now(UTC)
        location = await store.ingest_location(
            device,
            {
                "latitude": 12.9716,
                "longitude": 77.5946,
                "speed_kph": 31.2,
                "heading_degrees": 90.0,
                "altitude_m": 920.0,
                "accuracy_m": 5.0,
                "recorded_at": recorded_at,
            },
        )
        assert location["device_id"] == created["id"]
        assert location["latitude"] == pytest.approx(12.9716)

        latest = await store.latest_location(owner_id, created["id"])
        assert latest is not None
        assert latest["longitude"] == pytest.approx(77.5946)

        history = await store.location_history(owner_id, created["id"], 10)
        assert len(history) == 1

        geojson = await store.map_locations(owner_id)
        assert geojson["type"] == "FeatureCollection"
        assert geojson["features"][0]["geometry"]["type"] == "Point"
        assert geojson["features"][0]["geometry"]["coordinates"] == pytest.approx(
            [77.5946, 12.9716]
        )

        cached = await store.redis.get(f"gps:device:{created['id']}:latest")
        assert json.loads(cached)["type"] == "location.updated"

        event = None
        for _ in range(10):
            message = await pubsub.get_message(
                ignore_subscribe_messages=True,
                timeout=0.5,
            )
            if message and message.get("data"):
                event = json.loads(message["data"])
                break
        assert event is not None
        assert event["device_id"] == created["id"]
        assert event["type"] == "location.updated"

        command = await store.create_command(
            owner_id,
            created["id"],
            "set_reporting_interval",
            {"reporting_interval_seconds": 60},
        )
        assert command is not None
        assert command["status"] == "queued"
        assert command["payload"]["reporting_interval_seconds"] == 60

        claimed = await store.claim_next_command(created["id"])
        assert claimed is not None
        assert claimed["id"] == command["id"]
        assert claimed["status"] == "delivered"

        assert await store.finish_command(
            created["id"], command["id"], "acknowledged", "accepted by test agent"
        )
        commands = await store.list_commands(owner_id, created["id"], 10)
        assert commands[0]["status"] == "acknowledged"
    finally:
        if pubsub is not None:
            await pubsub.aclose()
        if owner_id is not None:
            await store.pool.execute("DELETE FROM users WHERE id=$1", uuid.UUID(owner_id))
        await store.close()
