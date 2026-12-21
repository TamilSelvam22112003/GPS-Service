#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/.build/gps_tracker_app"

rm -rf "$BUILD_DIR"
"$ROOT_DIR/scripts/prepare_flutter_project.sh" "$BUILD_DIR"
cd "$BUILD_DIR"
flutter pub get
flutter analyze
flutter test
flutter build apk --release

echo
echo "APK created at:"
echo "$BUILD_DIR/build/app/outputs/flutter-apk/app-release.apk"
