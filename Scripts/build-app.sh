#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

DEFAULT_FEED_URL="https://github.com/p4cino/NotchRig/releases/download/appcast/appcast.xml"

VERSION="0.1.0"
BUILD_NUMBER=""
OUTPUT_DIR="dist"
FEED_URL="$DEFAULT_FEED_URL"
PUBLIC_ED_KEY="${SPARKLE_EDDSA_PUBLIC_KEY:-}"
SIGN_IDENTITY="-"
SKIP_BUILD=0

usage() {
  cat <<'EOF'
Usage: build-app.sh [options]
  --version <semver>        Release version or tag (default: 0.1.0)
  --build-number <ver>      Optional CFBundleVersion override
  --output-dir <dir>        Output directory for NotchRig.app (default: dist)
  --feed-url <https-url>    Sparkle appcast HTTPS URL
  --public-ed-key <base64>  Sparkle Ed25519 public key (default: $SPARKLE_EDDSA_PUBLIC_KEY)
  --sign-identity <id>      Code signing identity (default: "-")
  --skip-build              Skip swift build and reuse existing arm64 release binary
  -h, --help                Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || { echo "error: --version requires a value" >&2; exit 1; }
      VERSION="$2"
      shift 2
      ;;
    --build-number)
      [[ $# -ge 2 ]] || { echo "error: --build-number requires a value" >&2; exit 1; }
      BUILD_NUMBER="$2"
      shift 2
      ;;
    --output-dir)
      [[ $# -ge 2 ]] || { echo "error: --output-dir requires a value" >&2; exit 1; }
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --feed-url)
      [[ $# -ge 2 ]] || { echo "error: --feed-url requires a value" >&2; exit 1; }
      FEED_URL="$2"
      shift 2
      ;;
    --public-ed-key)
      [[ $# -ge 2 ]] || { echo "error: --public-ed-key requires a value" >&2; exit 1; }
      PUBLIC_ED_KEY="$2"
      shift 2
      ;;
    --sign-identity)
      [[ $# -ge 2 ]] || { echo "error: --sign-identity requires a value" >&2; exit 1; }
      SIGN_IDENTITY="$2"
      shift 2
      ;;
    --skip-build)
      SKIP_BUILD=1
      shift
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

if [[ "$(uname -s)" != "Darwin" || "$(uname -m)" != "arm64" ]]; then
  echo "error: build-app.sh requires macOS arm64 (got $(uname -s)/$(uname -m))" >&2
  exit 1
fi

if [[ -z "$OUTPUT_DIR" || "$OUTPUT_DIR" == "/" ]]; then
  echo "error: invalid --output-dir: '$OUTPUT_DIR'" >&2
  exit 1
fi

if [[ -z "$SIGN_IDENTITY" ]]; then
  echo "error: --sign-identity must not be empty" >&2
  exit 1
fi

# Validate version tag and extract metadata
META_OUTPUT="$(python3 "$SCRIPT_DIR/release_metadata.py" --tag "$VERSION" --format github-output)"
SHORT_VERSION="$(printf '%s\n' "$META_OUTPUT" | sed -n 's/^short_version=//p')"
BUNDLE_VERSION="$(printf '%s\n' "$META_OUTPUT" | sed -n 's/^bundle_version=//p')"
if [[ -z "$SHORT_VERSION" || -z "$BUNDLE_VERSION" ]]; then
  echo "error: failed to parse release metadata for '$VERSION'" >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR_ABS="$(cd "$OUTPUT_DIR" && pwd)"
if [[ -z "$OUTPUT_DIR_ABS" || "$OUTPUT_DIR_ABS" == "/" ]]; then
  echo "error: resolved output directory cannot be '/'" >&2
  exit 1
fi

ENTITLEMENTS="$REPO_ROOT/Packaging/NotchRig.entitlements"
TEMPLATE_PLIST="$REPO_ROOT/Packaging/Info.plist.template"
if [[ ! -f "$ENTITLEMENTS" ]]; then
  echo "error: missing entitlements file: $ENTITLEMENTS" >&2
  exit 1
fi
if [[ ! -f "$TEMPLATE_PLIST" ]]; then
  echo "error: missing Info.plist template: $TEMPLATE_PLIST" >&2
  exit 1
fi

cd "$REPO_ROOT"

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  echo "Building NotchRigApp (arm64 release)..."
  swift build -c release --arch arm64 -Xswiftc -warnings-as-errors
fi

BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
BINARY_PATH="$BIN_DIR/NotchRigApp"
if [[ ! -x "$BINARY_PATH" ]]; then
  echo "error: built binary not found or not executable at $BINARY_PATH" >&2
  exit 1
fi

ARCHS="$(lipo -archs "$BINARY_PATH")"
if [[ "$ARCHS" != "arm64" ]]; then
  echo "error: expected arm64 binary, got '$ARCHS'" >&2
  exit 1
fi

locate_sparkle_framework() {
  if [[ -d "$BIN_DIR/Sparkle.framework" ]]; then
    printf '%s\n' "$BIN_DIR/Sparkle.framework"
    return 0
  fi
  if [[ -d "$REPO_ROOT/.build/artifacts" ]]; then
    local found
    found="$(find "$REPO_ROOT/.build/artifacts" -path "*/Sparkle.xcframework/macos-*/Sparkle.framework" -type d | head -n 1 || true)"
    if [[ -n "$found" && -d "$found" ]]; then
      printf '%s\n' "$found"
      return 0
    fi
  fi
  return 1
}

SPARKLE_SRC="$(locate_sparkle_framework || true)"
if [[ -z "$SPARKLE_SRC" ]]; then
  echo "error: Sparkle.framework not found in $BIN_DIR or $REPO_ROOT/.build/artifacts" >&2
  exit 1
fi

STAGE_DIR="$(mktemp -d)"
TMP_DEST=""
cleanup() {
  rm -rf "$STAGE_DIR"
  if [[ -n "$TMP_DEST" && -e "$TMP_DEST" ]]; then
    rm -rf "$TMP_DEST"
  fi
}
trap cleanup EXIT

STAGE_APP="$STAGE_DIR/NotchRig.app"
mkdir -p \
  "$STAGE_APP/Contents/MacOS" \
  "$STAGE_APP/Contents/Resources" \
  "$STAGE_APP/Contents/Frameworks"

cp "$BINARY_PATH" "$STAGE_APP/Contents/MacOS/NotchRig"
chmod 755 "$STAGE_APP/Contents/MacOS/NotchRig"

printf 'APPL????' > "$STAGE_APP/Contents/PkgInfo"

PLIST_ARGS=(
  --template "$TEMPLATE_PLIST"
  --output "$STAGE_APP/Contents/Info.plist"
  --version "$VERSION"
  --feed-url "$FEED_URL"
)
if [[ -n "$BUILD_NUMBER" ]]; then
  PLIST_ARGS+=(--build-number "$BUILD_NUMBER")
fi
if [[ -n "$PUBLIC_ED_KEY" ]]; then
  PLIST_ARGS+=(--public-ed-key "$PUBLIC_ED_KEY")
fi
python3 "$SCRIPT_DIR/render_info_plist.py" "${PLIST_ARGS[@]}"

swift "$SCRIPT_DIR/generate-icon.swift" "$STAGE_APP/Contents/Resources/AppIcon.icns"

# Copy SwiftPM resource bundles if any exist
(
  shopt -s nullglob
  for bundle in "$BIN_DIR"/*.bundle; do
    ditto "$bundle" "$STAGE_APP/Contents/Resources/$(basename "$bundle")"
  done
)

# Ship the license and the notices with the app, as the AGPL requires of every distributed copy
ditto "$REPO_ROOT/LICENSE" "$STAGE_APP/Contents/Resources/LICENSE.txt"
ditto "$REPO_ROOT/NOTICE" "$STAGE_APP/Contents/Resources/NOTICE.txt"
ditto "$REPO_ROOT/THIRD_PARTY_NOTICES.md" "$STAGE_APP/Contents/Resources/THIRD_PARTY_NOTICES.md"

# Extract App Intents metadata before signing so it is sealed inside the app bundle
"$SCRIPT_DIR/extract-app-intents.sh" \
  --repo-root "$REPO_ROOT" \
  --bin-dir "$BIN_DIR" \
  --output "$STAGE_APP/Contents/Resources"

# Copy Sparkle.framework preserving symlinks
ditto "$SPARKLE_SRC" "$STAGE_APP/Contents/Frameworks/Sparkle.framework"

# Clean LC_RPATH entries on Contents/MacOS/NotchRig
APP_BIN="$STAGE_APP/Contents/MacOS/NotchRig"
EXISTING_RPATHS="$(
  otool -l "$APP_BIN" | awk '
    $1 == "cmd" && $2 == "LC_RPATH" { in_rpath = 1; next }
    in_rpath && $1 == "path" { print $2; in_rpath = 0 }
  '
)"

HAS_FRAMEWORKS_RPATH=0
while IFS= read -r rpath; do
  [[ -z "$rpath" ]] && continue
  if [[ "$rpath" == "@executable_path/../Frameworks" ]]; then
    HAS_FRAMEWORKS_RPATH=1
  elif [[ "$rpath" == /* ]]; then
    install_name_tool -delete_rpath "$rpath" "$APP_BIN"
  fi
done <<< "$EXISTING_RPATHS"

if [[ "$HAS_FRAMEWORKS_RPATH" -eq 0 ]]; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BIN"
fi

if ! otool -L "$APP_BIN" | grep -q "@rpath/Sparkle.framework/Versions/B/Sparkle"; then
  echo "error: binary does not link @rpath/Sparkle.framework/Versions/B/Sparkle" >&2
  exit 1
fi

sign_sparkle_nested() {
  local identity="$1"
  local sparkle_fw="$STAGE_APP/Contents/Frameworks/Sparkle.framework"
  local sign_flags=(--force --sign "$identity")
  if [[ "$identity" != "-" ]]; then
    sign_flags+=(--options runtime --timestamp)
  fi

  local xpc_dir="$sparkle_fw/Versions/B/XPCServices"
  if [[ -d "$xpc_dir" ]]; then
    (
      shopt -s nullglob
      for xpc in "$xpc_dir"/*.xpc; do
        codesign "${sign_flags[@]}" "$xpc"
      done
    )
  fi

  if [[ -e "$sparkle_fw/Versions/B/Autoupdate" ]]; then
    codesign "${sign_flags[@]}" "$sparkle_fw/Versions/B/Autoupdate"
  fi
  if [[ -d "$sparkle_fw/Versions/B/Updater.app" ]]; then
    codesign "${sign_flags[@]}" "$sparkle_fw/Versions/B/Updater.app"
  fi
  codesign "${sign_flags[@]}" "$sparkle_fw"
}

if [[ "$SIGN_IDENTITY" != "-" ]]; then
  sign_sparkle_nested "$SIGN_IDENTITY"
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$STAGE_APP"
else
  codesign --force --sign - --entitlements "$ENTITLEMENTS" "$STAGE_APP"
  if ! codesign --verify --deep --strict "$STAGE_APP" 2>/dev/null; then
    sign_sparkle_nested "-"
    codesign --force --sign - --entitlements "$ENTITLEMENTS" "$STAGE_APP"
  fi
fi

# Self-checks before moving into place
plutil -lint "$STAGE_APP/Contents/Info.plist" >/dev/null
[[ "$(lipo -archs "$APP_BIN")" == "arm64" ]]
if ! otool -l "$APP_BIN" | grep -q "@executable_path/../Frameworks"; then
  echo "error: missing @executable_path/../Frameworks rpath" >&2
  exit 1
fi
if [[ ! -f "$STAGE_APP/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle" ]]; then
  echo "error: Sparkle.framework dylib missing inside app bundle" >&2
  exit 1
fi
if [[ ! -f "$STAGE_APP/Contents/Resources/Metadata.appintents/extract.actionsdata" ]]; then
  echo "error: Metadata.appintents/extract.actionsdata missing inside app bundle" >&2
  exit 1
fi
if [[ ! -f "$STAGE_APP/Contents/Resources/Metadata.appintents/version.json" ]]; then
  echo "error: Metadata.appintents/version.json missing inside app bundle" >&2
  exit 1
fi
if [[ ! -s "$STAGE_APP/Contents/Resources/LICENSE.txt" ]]; then
  echo "error: LICENSE.txt missing inside app bundle" >&2
  exit 1
fi
if [[ ! -s "$STAGE_APP/Contents/Resources/NOTICE.txt" ]]; then
  echo "error: NOTICE.txt missing inside app bundle" >&2
  exit 1
fi
if [[ ! -s "$STAGE_APP/Contents/Resources/THIRD_PARTY_NOTICES.md" ]]; then
  echo "error: THIRD_PARTY_NOTICES.md missing inside app bundle" >&2
  exit 1
fi
for resource_bundle in NotchRig_NotchCore NotchRig_NotchRigApp; do
  for language in en pl; do
    strings_file="$STAGE_APP/Contents/Resources/$resource_bundle.bundle/Contents/Resources/$language.lproj/Localizable.strings"
    if [[ ! -f "$strings_file" ]]; then
      echo "error: compiled $language localization missing: $strings_file" >&2
      exit 1
    fi
  done
done
# Verify every module whose source Localizable.xcstrings contains at least one entry ships
# compiled en/pl Localizable.strings inside Contents/Resources/NotchRig_<Module>.bundle.
# (xcstringstool omits .lproj folders for empty stub catalogs.)
NON_EMPTY_MODULES="$(
  python3 - "$REPO_ROOT/Sources" <<'PYEOF'
import json, pathlib, sys
sources = pathlib.Path(sys.argv[1])
for catalog in sorted(sources.glob("*/Resources/Localizable.xcstrings")):
    data = json.loads(catalog.read_text(encoding="utf-8"))
    if data.get("strings"):
        print(catalog.parent.parent.name)
PYEOF
)"
while IFS= read -r module; do
  [[ -z "$module" ]] && continue
  resource_bundle="NotchRig_${module}"
  for language in en pl; do
    strings_file="$STAGE_APP/Contents/Resources/$resource_bundle.bundle/Contents/Resources/$language.lproj/Localizable.strings"
    if [[ ! -f "$strings_file" ]]; then
      echo "error: compiled $language localization missing for non-empty catalog ($module): $strings_file" >&2
      exit 1
    fi
  done
done <<< "$NON_EMPTY_MODULES"
codesign --verify --deep --strict "$STAGE_APP"
ENTITLEMENTS_DUMP="$(codesign -d --entitlements - "$STAGE_APP" 2>&1)"
if [[ "$ENTITLEMENTS_DUMP" != *"com.apple.security.personal-information.calendars"* ]]; then
  echo "error: signed bundle is missing com.apple.security.personal-information.calendars entitlement" >&2
  echo "$ENTITLEMENTS_DUMP" >&2
  exit 1
fi

DEST_APP="$OUTPUT_DIR_ABS/NotchRig.app"
TMP_DEST="$OUTPUT_DIR_ABS/.NotchRig.app.staging.$$"
ditto "$STAGE_APP" "$TMP_DEST"
rm -rf "$DEST_APP"
mv "$TMP_DEST" "$DEST_APP"
TMP_DEST=""

echo "Built app bundle: $DEST_APP (version $SHORT_VERSION)"
