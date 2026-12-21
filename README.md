# GPS Service

A modular, multi-tenant GPS tracking platform foundation. The first implementation milestone establishes a safe device-ingestion boundary and a documented path toward live tracking, history, geofencing and web/mobile clients.

## Current status

- [x] Repository and development branch established
- [x] Python asyncio TCP gateway foundation
- [x] GT06 frame boundary and CRC-16/X.25 validation
- [x] GT06 login IMEI extraction and login acknowledgement builder
- [x] Configuration via environment variables
- [x] Container-based local development
- [x] Unit tests and CI workflow
- [ ] Persistent device registry and tenant ownership
- [ ] Redis live-state adapter
- [ ] PostgreSQL/PostGIS history and migrations
- [ ] Authenticated REST and WebSocket APIs
- [ ] Device-specific protocol conformance tests
- [ ] Web dashboard and mobile application

> **Protocol safety:** GT06 is a family of device/firmware variants. This gateway intentionally implements only the framing, checksum, login extraction and ACK foundation. Do not connect production trackers until the exact model/firmware packet captures have been validated against the decoder and ACK behavior. Unknown and invalid packets are rejected; the server does not guess telemetry layouts.

## Architecture

```text
GPS tracker
   | TCP (cellular data)
   v
Async ingestion gateway :5023
   | frame validation / CRC / IMEI
   v
Device registry + protocol adapters
   | normalized telemetry events
   +--> Redis (latest position)
   +--> PostgreSQL + PostGIS (history)
   +--> event processor (geofence / speed)
   +--> WebSocket broker (authorized subscribers)
   v
REST API + Web dashboard + mobile client
```

## Local development

Requirements: Python 3.12+, Docker Engine and Docker Compose plugin.

```bash
cp .env.example .env
docker compose up --build
```

The TCP gateway listens on port 5023. The HTTP health endpoint listens on port 8000.

Run tests locally:

```bash
python -m venv .venv
. .venv/bin/activate
pip install -e '.[dev]'
pytest -q
```

## Configuration

See [.env.example](.env.example). Never commit real tracker IMEIs, credentials, API keys, production database URLs or private certificates.

## Deployment notes

- Place the TCP listener behind a cloud firewall/security group and expose only the required tracker port.
- Use TLS/VPN or a private APN where supported by the tracker and carrier. Plain GT06 over TCP is not encrypted.
- Provision devices through an authenticated administrative workflow; do not trust an IMEI as a secret or as proof of ownership.
- Enforce per-tenant authorization on every REST and WebSocket subscription.
- Use durable database writes, bounded queues, backpressure, connection limits, rate limits, monitoring and backups before production rollout.
- Do not expose Redis or PostgreSQL publicly.
- Confirm tracker protocol, APN, keepalive and ACK requirements using the exact vendor documentation and packet captures.

## Project layout

```text
src/gps_service/
  main.py              # HTTP health API and TCP gateway lifecycle
  config.py            # validated environment configuration
  protocol/gt06.py     # GT06 frame and login primitives
tests/
  test_gt06.py
```

## Roadmap

1. Validate the target tracker model and firmware using captured login, heartbeat, GPS and alarm packets.
2. Complete protocol adapters with golden packet fixtures and fuzz tests.
3. Add tenant-aware device provisioning and persistence.
4. Add Redis live state, PostgreSQL/PostGIS history and replay-safe ingestion.
5. Add geofence/speed event processing and authorized WebSocket fan-out.
6. Build the web dashboard, then mobile client.
7. Add observability, load tests, security review and staged deployment.

## License

Not yet selected. Add a license before accepting external contributions.
