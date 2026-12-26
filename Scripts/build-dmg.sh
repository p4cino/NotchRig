#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

APP_PATH=""
VERSION=""
OUTPUT_DIR="dist"

usage() {
  cat <<'EOF'
Usage: build-dmg.sh --app <path/to/NotchHub.app> [options]
  --app <path>          Path to built NotchHub.app bundle (required)
  --version <semver>    Release version (defaults to CFBundleShortVersionString in Info.plist)
  --output-dir <dir>    Output directory for DMG and .sha256 (default: dist)
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      [[ $# -ge 2 ]] || { echo "error: --app requires a value" >&2; exit 1; }
      APP_PATH="$2"
      shift 2
      ;;
    --version)
      [[ $# -ge 2 ]] || { echo "error: --version requires a value" >&2; exit 1; }
      VERSION="$2"
      shift 2
      ;;
    --output-dir)
      [[ $# -ge 2 ]] || { echo "error: --output-dir requires a value" >&2; exit 1; }
      OUTPUT_DIR="$2"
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

if [[ -z "$APP_PATH" ]]; then
  echo "error: --app is required" >&2
  usage >&2
  exit 1
fi

if [[ ! -d "$APP_PATH" || "${APP_PATH##*.}" != "app" || ! -f "$APP_PATH/Contents/Info.plist" ]]; then
  echo "error: --app must point to a valid .app bundle with Contents/Info.plist: $APP_PATH" >&2
  exit 1
fi

if [[ -z "$OUTPUT_DIR" || "$OUTPUT_DIR" == "/" ]]; then
  echo "error: invalid --output-dir: '$OUTPUT_DIR'" >&2
  exit 1
fi

if [[ -z "$VERSION" ]]; then
  VERSION="$(python3 - "$APP_PATH/Contents/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as fh:
    data = plistlib.load(fh)
val = data.get("CFBundleShortVersionString", "")
if not isinstance(val, str) or not val:
    raise SystemExit("CFBundleShortVersionString missing in Info.plist")
print(val)
PY
)"
fi

META_OUTPUT="$(python3 "$SCRIPT_DIR/release_metadata.py" --tag "$VERSION" --format github-output)"
DMG_NAME="$(printf '%s\n' "$META_OUTPUT" | sed -n 's/^dmg_filename=//p')"
if [[ -z "$DMG_NAME" ]]; then
  echo "error: failed to determine DMG filename for version '$VERSION'" >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR_ABS="$(cd "$OUTPUT_DIR" && pwd)"
if [[ -z "$OUTPUT_DIR_ABS" || "$OUTPUT_DIR_ABS" == "/" ]]; then
  echo "error: resolved output directory cannot be '/'" >&2
  exit 1
fi

WORK_DIR="$(mktemp -d)"
STAGE_DIR="$WORK_DIR/dmg-stage"
cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$STAGE_DIR"
ditto "$APP_PATH" "$STAGE_DIR/NotchHub.app"
ln -s /Applications "$STAGE_DIR/Applications"
find "$STAGE_DIR" -name '.DS_Store' -delete
find "$STAGE_DIR" -exec touch -h -t 202601010000 {} +

TMP_DMG="$WORK_DIR/$DMG_NAME"
hdiutil create \
  -volname "Notch Hub" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  -fs HFS+ \
  "$TMP_DMG"

FINAL_DMG="$OUTPUT_DIR_ABS/$DMG_NAME"
mv -f "$TMP_DMG" "$FINAL_DMG"

hdiutil verify "$FINAL_DMG"
(
  cd "$OUTPUT_DIR_ABS"
  shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256"
)

echo "Built DMG: $FINAL_DMG"
echo "Checksum:  $OUTPUT_DIR_ABS/${DMG_NAME}.sha256"
