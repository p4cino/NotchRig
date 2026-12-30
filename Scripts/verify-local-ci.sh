#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "==> 1/4 Formatting lint"
swift format lint --strict --recursive Sources Tests Package.swift

echo "==> 2/4 Debug build (-warnings-as-errors)"
swift build -Xswiftc -warnings-as-errors

echo "==> 3/4 Tests (-warnings-as-errors)"
swift test -Xswiftc -warnings-as-errors

echo "==> 4/4 App bundle build & signing verification"
./Scripts/build-app.sh --output-dir "$TMP_DIR"

APP_BUNDLE="$TMP_DIR/NotchRig.app"
codesign --verify --deep --strict "$APP_BUNDLE"
ENTITLEMENTS_DUMP="$(codesign -d --entitlements - "$APP_BUNDLE" 2>&1)"
if [[ "$ENTITLEMENTS_DUMP" != *"com.apple.security.personal-information.calendars"* ]]; then
  echo "error: signed bundle is missing com.apple.security.personal-information.calendars entitlement" >&2
  echo "$ENTITLEMENTS_DUMP" >&2
  exit 1
fi

echo ""
echo "PASS: local CI and packaging verification succeeded."
echo "  - Format lint: OK"
echo "  - Build (-warnings-as-errors): OK"
echo "  - Tests (-warnings-as-errors): OK"
echo "  - App bundle signature (--verify --deep --strict): OK"
echo "  - Calendar entitlement present: OK"
