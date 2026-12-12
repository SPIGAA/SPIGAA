#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: iOS builds require macOS and Xcode." >&2
  exit 1
fi

command -v flutter >/dev/null || {
  echo "Error: Flutter is not on PATH." >&2
  exit 1
}
command -v pod >/dev/null || {
  echo "Error: CocoaPods is required. Install it, then retry." >&2
  exit 1
}

EXTRA_ARGS=()
[[ -n "${BUILD_NAME:-}" ]] && EXTRA_ARGS+=(--build-name "$BUILD_NAME")
[[ -n "${BUILD_NUMBER:-}" ]] && EXTRA_ARGS+=(--build-number "$BUILD_NUMBER")

# ${arr[@]+...} avoids "unbound variable" on an empty array in macOS bash 3.2
flutter build ipa --release --no-codesign ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}

ARCHIVE="$ROOT/build/ios/archive/Runner.xcarchive"
APP="$ARCHIVE/Products/Applications/Runner.app"
OUTPUT_DIR="$ROOT/build/ios/ipa"
OUTPUT="$OUTPUT_DIR/StudentPortal-sideload.ipa"

if [[ ! -d "$APP" ]]; then
  echo "Error: Expected app was not found in the Xcode archive: $APP" >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/student-portal-ipa.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

mkdir "$STAGING_DIR/Payload"
ditto "$APP" "$STAGING_DIR/Payload/Runner.app"

# Set SKIP_ADHOC_CODESIGN=1 for an unsigned IPA / compile-only verification.
if [[ "${SKIP_ADHOC_CODESIGN:-0}" != "1" ]]; then
  # SideStore reads requested capabilities (including App Groups) from the
  # Mach-O code-signature entitlements. Preserve those in ad-hoc signatures;
  # SideStore replaces these signatures with the user's provisioning profile.
  codesign --force --sign - --timestamp=none \
    --entitlements "$ROOT/ios/TodayWidget/TodayWidget.entitlements" \
    "$STAGING_DIR/Payload/Runner.app/PlugIns/TodayWidget.appex/TodayWidget"
  codesign --force --sign - --timestamp=none \
    --entitlements "$ROOT/ios/Runner/Runner.entitlements" \
    "$STAGING_DIR/Payload/Runner.app/Runner"
fi

(cd "$STAGING_DIR" && /usr/bin/zip -qry "$OUTPUT" Payload)

if [[ "${SKIP_ADHOC_CODESIGN:-0}" == "1" ]]; then
  echo "Created unsigned IPA (no code signing): $OUTPUT"
else
  echo "Created SideStore-ready IPA (ad-hoc signatures; SideStore will re-sign): $OUTPUT"
fi
