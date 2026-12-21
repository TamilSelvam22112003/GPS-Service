#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/.build/gps_tracker_app"

rm -rf "$BUILD_DIR"
"$ROOT_DIR/scripts/prepare_flutter_project.sh" "$BUILD_DIR"
cd "$BUILD_DIR"
flutter pub get
flutter build ios --simulator --release

echo
echo "iOS Simulator app created at:"
echo "$BUILD_DIR/build/ios/iphonesimulator/Runner.app"
echo "This is a simulator build, not a signed device IPA."
