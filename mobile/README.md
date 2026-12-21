# GPS Fleet Android app

## Features

- Account registration and sign-in using the GPS Service API.
- Tracker provisioning with one-time display of its device token.
- Live fleet map using the authenticated GeoJSON endpoint, refreshed every 15 seconds.
- Per-device location history.
- Command queue creation and status polling for location requests and reporting intervals.
- Configurable API base URL for physical phones and Android emulators.

## Build locally

From the repository root:

    bash scripts/prepare_flutter_project.sh /tmp/gps_tracker_app
    cd /tmp/gps_tracker_app
    flutter pub get
    flutter analyze
    flutter test
    flutter build apk --release

The APK is written to build/app/outputs/flutter-apk/app-release.apk.

## Connect a physical Android phone

1. Start the GPS Service API on the Ubuntu host.
2. Find the host's reachable LAN IP with hostname -I.
3. Ensure the phone and server are on a network that permits phone-to-server traffic.
4. Install the APK and open GPS Fleet.
5. Open Server settings and enter http://<server-lan-ip>:8000 for a local development server.
6. Register an account or sign in.

10.0.2.2 is the Android emulator's special host alias and is not the correct address for a physical phone. A VirtualBox guest should use bridged networking or another explicitly routed arrangement.

## Current device-protocol limitations

The map, history and command pages consume the existing application APIs. They do not independently decode tracker packets. The raw GT06 listener currently accepts provisioned login frames but still needs exact model/firmware packet captures and a verified GPS/heartbeat decoder. Commands are queued by the API; the current raw TCP listener does not yet transmit them to physical trackers. Use a protocol-specific integration agent that polls the device command endpoint until raw TCP command support is implemented and tested.

## Map tiles

The initial map layer uses OpenStreetMap's public tile endpoint and displays attribution. Review the tile usage policy before production or high-volume use; use a contracted tile provider or self-hosted tile service for fleet-scale production traffic.

## Session handling

The access token is held in app memory for the current session. Signing out or restarting the app requires signing in again. Use HTTPS and a platform secure token store before production release.
