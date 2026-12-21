#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <destination-directory>" >&2
  exit 2
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST_DIR="$1"

if [[ -e "$DEST_DIR" ]]; then
  echo "Refusing to overwrite existing directory: $DEST_DIR" >&2
  exit 1
fi

mkdir -p "$(dirname "$DEST_DIR")"
flutter create --no-pub \
  --platforms=android,ios \
  --org com.gpsservice \
  --project-name gps_tracker_app \
  "$DEST_DIR"

cp "$ROOT_DIR/mobile/pubspec.yaml" "$DEST_DIR/pubspec.yaml"
cp "$ROOT_DIR/mobile/analysis_options.yaml" "$DEST_DIR/analysis_options.yaml"
rm -rf "$DEST_DIR/lib" "$DEST_DIR/test"
cp -R "$ROOT_DIR/mobile/lib" "$DEST_DIR/lib"
cp -R "$ROOT_DIR/mobile/test" "$DEST_DIR/test"
cp "$ROOT_DIR/mobile/android/AndroidManifest.xml" \
  "$DEST_DIR/android/app/src/main/AndroidManifest.xml"

echo "Flutter project prepared at: $DEST_DIR"
