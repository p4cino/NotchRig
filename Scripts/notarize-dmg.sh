#!/usr/bin/env bash
set +x
set -euo pipefail

# Signs, notarizes, staples, validates, and updates the SHA-256 checksum for a release DMG.
# Requires a Developer ID Application signing identity already available in the keychain
# and an App Store Connect API key (.p8) file.

DMG_PATH=""
APP_PATH=""
IDENTITY="${APPLE_SIGNING_IDENTITY:-}"
KEY_FILE=""
KEY_ID="${APPLE_NOTARY_KEY_ID:-}"
ISSUER_ID="${APPLE_NOTARY_ISSUER_ID:-}"
TIMEOUT="15m"

usage() {
  cat <<'EOF'
Usage: notarize-dmg.sh --dmg <path> --app <path> --key-file <path> [options]
  --dmg <path>          Path to built .dmg file (required)
  --app <path>          Path to built .app bundle to verify (required)
  --identity <id>       Code signing identity (default: $APPLE_SIGNING_IDENTITY)
  --key-file <path>     Path to App Store Connect API key .p8 file (required)
  --key-id <id>         App Store Connect API Key ID (default: $APPLE_NOTARY_KEY_ID)
  --issuer-id <uuid>    App Store Connect API Issuer ID (default: $APPLE_NOTARY_ISSUER_ID)
  --timeout <duration>  notarytool wait timeout (default: 15m)
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dmg)
      [[ $# -ge 2 ]] || { echo "error: --dmg requires a value" >&2; exit 1; }
      DMG_PATH="$2"
      shift 2
      ;;
    --app)
      [[ $# -ge 2 ]] || { echo "error: --app requires a value" >&2; exit 1; }
      APP_PATH="$2"
      shift 2
      ;;
    --identity)
      [[ $# -ge 2 ]] || { echo "error: --identity requires a value" >&2; exit 1; }
      IDENTITY="$2"
      shift 2
      ;;
    --key-file)
      [[ $# -ge 2 ]] || { echo "error: --key-file requires a value" >&2; exit 1; }
      KEY_FILE="$2"
      shift 2
      ;;
    --key-id)
      [[ $# -ge 2 ]] || { echo "error: --key-id requires a value" >&2; exit 1; }
      KEY_ID="$2"
      shift 2
      ;;
    --issuer-id)
      [[ $# -ge 2 ]] || { echo "error: --issuer-id requires a value" >&2; exit 1; }
      ISSUER_ID="$2"
      shift 2
      ;;
    --timeout)
      [[ $# -ge 2 ]] || { echo "error: --timeout requires a value" >&2; exit 1; }
      TIMEOUT="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: notarize-dmg.sh requires macOS" >&2
  exit 1
fi

if [[ -z "$DMG_PATH" || ! -f "$DMG_PATH" || "${DMG_PATH##*.}" != "dmg" ]]; then
  echo "error: --dmg must point to an existing .dmg file" >&2
  exit 1
fi

if [[ -z "$APP_PATH" || ! -d "$APP_PATH" || "${APP_PATH##*.}" != "app" ]]; then
  echo "error: --app must point to an existing .app bundle" >&2
  exit 1
fi

if [[ -z "$KEY_FILE" || ! -f "$KEY_FILE" || ! -r "$KEY_FILE" ]]; then
  echo "error: --key-file must point to a readable .p8 file" >&2
  exit 1
fi

if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]]; then
  echo "error: --identity must be a non-empty Developer ID signing identity (not '-')" >&2
  exit 1
fi

if [[ -z "$KEY_ID" || -z "$ISSUER_ID" ]]; then
  echo "error: --key-id and --issuer-id are required" >&2
  exit 1
fi

echo "Signing DMG with Developer ID identity..."
codesign --force --timestamp --sign "$IDENTITY" "$DMG_PATH"

echo "Submitting DMG for notarization (timeout: $TIMEOUT)..."
SUBMIT_JSON="$(xcrun notarytool submit "$DMG_PATH" \
  --key "$KEY_FILE" \
  --key-id "$KEY_ID" \
  --issuer "$ISSUER_ID" \
  --wait \
  --timeout "$TIMEOUT" \
  --output-format json)"

NOTARY_SUBMIT_JSON="$SUBMIT_JSON" python3 - <<'PY'
import json, os, sys

try:
    data = json.loads(os.environ["NOTARY_SUBMIT_JSON"])
except json.JSONDecodeError as exc:
    raise SystemExit(f"error: failed to parse notarytool JSON output: {exc}")

submission_id = data.get("id", "unknown")
status = data.get("status", "unknown")
message = data.get("message", "")

print(f"Notarization submission {submission_id}: {status}")
if message:
    print(f"Message: {message}")

if status != "Accepted":
    print(
        f"error: notarization did not succeed (status={status}). "
        f"Inspect logs with: xcrun notarytool log {submission_id}",
        file=sys.stderr,
    )
    raise SystemExit(1)
PY

echo "Stapling notarization ticket to DMG..."
xcrun stapler staple "$DMG_PATH"

echo "Validating stapled ticket, code signatures, and Gatekeeper assessment..."
xcrun stapler validate "$DMG_PATH"
codesign --verify --deep --strict "$APP_PATH"
codesign --verify --verbose=2 "$DMG_PATH"
spctl -a -t open --context context:primary-signature -v "$DMG_PATH"

# Recompute .sha256 AFTER stapling, matching Scripts/build-dmg.sh format byte-for-byte.
DMG_DIR="$(cd "$(dirname "$DMG_PATH")" && pwd)"
DMG_NAME="$(basename "$DMG_PATH")"
(
  cd "$DMG_DIR"
  shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256"
)

echo "Notarized and stapled DMG: $DMG_DIR/$DMG_NAME"
echo "Updated checksum:          $DMG_DIR/${DMG_NAME}.sha256"
