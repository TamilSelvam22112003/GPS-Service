# GPS Service

GPS Service is the integration backend for a GPS fleet product. It connects authenticated application users, provisioned devices, normalized location telemetry, map-ready GeoJSON, realtime location updates and a database-backed device command queue.

This is an integration milestone, not a production-certified fleet system. Tracker wire-protocol compatibility, operational security and deployment must be validated before live-fleet use.

## Platform architecture

GPS tracker or device integration agent
  -> GT06 TCP (current login/framing foundation)
  -> HTTPS device-token telemetry API (normalized positions)
  -> FastAPI integration server
       -> account registration, login and signed access tokens
       -> tenant-owned device provisioning and device tokens
       -> location ingestion and history
       -> GeoJSON map endpoint
       -> Redis Pub/Sub location events to WebSocket clients
       -> database-backed command queue for device polling agents
  -> PostgreSQL + PostGIS (users, devices, telemetry, commands)
  -> Redis (latest positions and realtime tenant channels)
  -> Flutter app, web dashboard and mapping SDK

## API endpoints

All application routes require an Authorization: Bearer access-token header, except registration and login. Device-agent routes use the X-Device-Token header.

| Method | Endpoint | Purpose |
|---|---|---|
| POST | /api/v1/auth/register | Create an account |
| POST | /api/v1/auth/login | Issue an access token |
| GET | /api/v1/me | Validate the signed-in user |
| POST | /api/v1/devices | Provision a tracker and issue a device token once |
| GET | /api/v1/devices | List devices owned by the user |
| POST | /api/v1/telemetry/locations | Ingest a normalized position using a device token |
| GET | /api/v1/devices/{id}/location | Fetch latest position |
| GET | /api/v1/devices/{id}/locations | Fetch bounded location history |
| GET | /api/v1/map/locations | Latest positions as GeoJSON |
| WS | /api/v1/ws | Receive authenticated location.updated events |
| POST | /api/v1/devices/{id}/commands | Queue an allow-listed command |
| GET | /api/v1/devices/{id}/commands | Read command status |
| POST | /api/v1/device/commands/next | Device agent claims the next command |
| POST | /api/v1/device/commands/{id}/result | Device agent reports command outcome |

## Run the local stack

Requirements: Docker Engine and Docker Compose plugin.

1. Copy .env.example to .env.
2. Run docker compose up --build.

Services:
- HTTP API: http://localhost:8000
- OpenAPI / Swagger UI: http://localhost:8000/docs
- Tracker TCP listener: localhost:5023
- PostgreSQL/PostGIS and Redis run on the internal Compose network.

Check API and dependency readiness:

    curl http://localhost:8000/health
    curl http://localhost:8000/ready

The sample database password and JWT secret are for local development only. Before deployment, configure a unique AUTH_SECRET of at least 32 characters, a strong database password, Redis authentication/TLS, HTTPS, explicit CORS origins, backups and firewall rules. Set APP_ENV=production; startup validation rejects the development-only JWT secret.

## Quick API test

Register an account:

    curl -X POST http://localhost:8000/api/v1/auth/register \
      -H 'Content-Type: application/json' \
      -d '{"email":"operator@example.com","password":"correct-horse-battery-1"}'

Use the returned access token to provision a tracker:

    curl -X POST http://localhost:8000/api/v1/devices \
      -H 'Authorization: Bearer YOUR_ACCESS_TOKEN' \
      -H 'Content-Type: application/json' \
      -d '{"name":"Truck 01","imei":"123456789012345","protocol":"generic"}'

The response contains a random device_token exactly once. Store it in the device integration agent. Submit a normalized location:

    curl -X POST http://localhost:8000/api/v1/telemetry/locations \
      -H 'X-Device-Token: YOUR_DEVICE_TOKEN' \
      -H 'Content-Type: application/json' \
      -d '{"latitude":12.9716,"longitude":77.5946,"speed_kph":34.5,"heading_degrees":92,"recorded_at":"2026-12-21T12:00:00Z"}'

Fetch map data:

    curl http://localhost:8000/api/v1/map/locations \
      -H 'Authorization: Bearer YOUR_ACCESS_TOKEN'

The result is a GeoJSON FeatureCollection with longitude/latitude Point coordinates. Consume it in Leaflet, MapLibre or another mapping SDK. The backend does not assume a paid map-tile provider or embed map API keys.

## Device commands

The command queue currently accepts:
- request_location
- set_reporting_interval with a validated 10–86400 second interval

A device integration agent authenticates with X-Device-Token, polls the command claim endpoint, executes only actions implemented by its hardware protocol, and reports the result. A command being queued or marked delivered does not prove that a physical tracker executed it.

The raw GT06 TCP handler currently validates framing/checksum, checks whether a login IMEI is provisioned, and sends a login ACK. It does not yet decode GPS, heartbeat or alarm telemetry or transmit queued commands over the tracker TCP session. Those functions require packet captures and the exact tracker model/firmware. IMEI allow-listing is not cryptographic device authentication.


## Mobile app

The Flutter app in mobile/ now includes account registration and sign-in, tracker provisioning, a GeoJSON-backed OpenStreetMap fleet view (15-second polling), per-device location history, and command queue/status screens. Open mobile/README.md for installation and phone-to-server setup.

The app keeps the access token in memory for the current session only. The map uses the public OpenStreetMap tile endpoint and must be migrated to a production tile service or self-hosted tiles before high-volume use. The app can queue the two API-supported commands, but physical execution still depends on a protocol-specific device agent; the raw GT06 TCP listener does not yet transmit queued commands.

## Security and data handling

- User passwords use PBKDF2-HMAC-SHA256; device tokens are random and only SHA-256 hashes are stored.
- User/device ownership is checked in data queries.
- PostgreSQL/PostGIS stores telemetry history; Redis stores a latest-position cache and publishes per-tenant live events.
- Location input enforces coordinate, speed, heading and timestamp bounds.
- The command API is allow-listed; arbitrary shell or raw tracker payloads are not accepted.

## Run checks

    python -m venv .venv
    . .venv/bin/activate
    pip install -e '.[dev]'
    ruff check src tests
    pytest -q

## Production-readiness work still required

- Validate exact tracker model/firmware and implement golden packet tests for location, heartbeat, alarm and command frames.
- Add secure tracker transport/private APN/VPN and hardware-supported command framing.
- Email verification, password reset, token revocation/refresh, MFA and abuse controls.
- API rate limits, audit logs, device-token rotation/revocation and external secret management.
- Versioned database migrations, Redis TLS/auth, retention policy and backup/restore tests.
- Multi-process WebSocket delivery, load/failure tests, observability and alerts.
- Validate the Android account, device, map, history and command screens on physical devices; complete and validate the iOS release path.
- Staged deployment with HTTPS and production monitoring.

## License

Not yet selected.
