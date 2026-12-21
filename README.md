# GPS Service

A modular GPS tracking platform under active development. The current branch contains an asynchronous GT06 TCP ingestion foundation and a Flutter mobile connectivity preview. It is **not yet a production GPS fleet-management service**.

## Verified scope versus remaining work

- [x] Python 3.12 / FastAPI service foundation
- [x] Async TCP listener and GT06 frame-boundary / CRC validation
- [x] Common GT06 login IMEI extraction and login ACK primitive
- [x] HTTP health endpoints: `/health` and `/ready`
- [x] Flutter app foundation for server health checks
- [x] Android release APK and iOS Simulator build workflows (build results are published only after CI succeeds)
- [ ] Device provisioning and device-to-tenant authentication
- [ ] Verified telemetry decoding for the exact tracker model / firmware
- [ ] Redis live state and PostgreSQL/PostGIS history
- [ ] Authenticated REST APIs and WebSocket subscriptions
- [ ] Live map, device list, trip history, alerts and geofencing
- [ ] Signed iOS IPA and App Store / TestFlight distribution
- [ ] Production deployment, security review, load tests, monitoring and backups

> **Protocol safety:** GT06 is a family of device/firmware variants. The gateway currently implements framing, checksum validation, login extraction and a login ACK foundation. It does not yet decode GPS location, heartbeat or alarm telemetry. Do not connect production trackers until packet captures from the exact hardware and firmware have been validated.

## Architecture target

```text
GPS tracker
   | TCP / UDP
   v
Protocol ingestion gateway
   | validated device identity + decoded packets
   v
Device registry / tenant authorization
   +--> Redis (latest position)
   +--> PostgreSQL + PostGIS (history)
   +--> event processor (geofence / speed / ignition)
   v
Authenticated REST + WebSocket APIs
   +--> Web dashboard
   +--> Flutter Android / iOS app
```

## Run the backend locally

Requirements: Python 3.12+, Docker Engine and Docker Compose plugin.

```bash
cp .env.example .env
docker compose up --build
```

The current TCP listener listens on port 5023 and the HTTP health API on port 8000.

Run backend checks:

```bash
python -m venv .venv
. .venv/bin/activate
pip install -e '.[dev]'
ruff check src tests
pytest -q
```

## Build and install the Android preview

Requirements: Flutter stable, Android SDK and Java 17.

```bash
bash scripts/build_android_apk.sh
```

The output is:

```text
.build/gps_tracker_app/build/app/outputs/flutter-apk/app-release.apk
```

Install it on a connected Android device with:

```bash
adb install -r .build/gps_tracker_app/build/app/outputs/flutter-apk/app-release.apk
```

The app initially uses `http://10.0.2.2:8000`, which addresses the host machine from the Android emulator. On a physical phone, open Settings in the app and enter the reachable server URL, for example `http://192.168.1.20:8000`. The phone and server must be able to reach each other, and the host firewall must allow the HTTP port.

This app currently checks only `GET /health`. It does not show real device locations because the corresponding authenticated device and telemetry APIs do not exist yet. Cleartext HTTP is enabled only to simplify local LAN testing; production deployment must use HTTPS and disable cleartext traffic.

## iOS

`bash scripts/build_ios_simulator.sh` builds an iOS Simulator app on macOS. A simulator build is **not an IPA** and cannot be installed on a physical iPhone. Device IPA distribution requires Apple signing credentials, a provisioning profile and a suitable Apple Developer distribution workflow. Do not put signing certificates or passwords in source control.

## GitHub Actions artifacts

The `Mobile app build` workflow:
1. Runs Flutter analysis and widget tests.
2. Builds a release Android APK.
3. Builds an iOS Simulator app (not a signed IPA).

After a successful run, download the Android artifact from the run's **Artifacts** section. Artifacts expire after 14 days. No download should be treated as available until the corresponding workflow run has completed successfully.

## Production deployment blockers

- Register and authenticate trackers; an IMEI is an identifier, not a secret or proof of ownership.
- Implement and conformance-test tracker-specific telemetry decoders with golden packet captures.
- Add tenant-aware APIs, access tokens, rate limits and authorization for every device query and stream.
- Add durable writes, migrations, Redis/PostGIS, queues, backpressure, observability and backups.
- Use TLS/VPN or private APN for tracker transport where supported. Plain GT06/TCP is not encrypted.
- Complete security review, load/failure tests, staged rollout and operational monitoring before production use.

## License

Not yet selected. Add a license before accepting external contributions.
