#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT=""
BIN_DIR=""
OUTPUT_DIR=""

usage() {
  cat <<'EOF'
Usage: extract-app-intents.sh --repo-root <dir> --bin-dir <dir> --output <resources-dir>
  --repo-root <dir>       Repository root containing Sources/NotchCore and Sources/NotchHubApp
  --bin-dir <dir>         SwiftPM Release build products directory (from --show-bin-path)
  --output <dir>          App Contents/Resources directory where Metadata.appintents is written
  -h, --help              Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo-root)
      [[ $# -ge 2 ]] || { echo "error: --repo-root requires a value" >&2; exit 1; }
      REPO_ROOT="$2"
      shift 2
      ;;
    --bin-dir)
      [[ $# -ge 2 ]] || { echo "error: --bin-dir requires a value" >&2; exit 1; }
      BIN_DIR="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || { echo "error: --output requires a value" >&2; exit 1; }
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

if [[ "$(uname -s)" != "Darwin" || "$(uname -m)" != "arm64" ]]; then
  echo "error: extract-app-intents.sh requires macOS arm64 (got $(uname -s)/$(uname -m))" >&2
  exit 1
fi

for pair in \
  "--repo-root:$REPO_ROOT" \
  "--bin-dir:$BIN_DIR" \
  "--output:$OUTPUT_DIR"; do
  flag="${pair%%:*}"
  val="${pair#*:}"
  if [[ -z "$val" || "$val" == "/" ]]; then
    echo "error: invalid or missing $flag: '$val'" >&2
    exit 1
  fi
done

if [[ ! -d "$REPO_ROOT" ]]; then
  echo "error: --repo-root directory does not exist: $REPO_ROOT" >&2
  exit 1
fi
if [[ ! -d "$BIN_DIR" ]]; then
  echo "error: --bin-dir directory does not exist: $BIN_DIR" >&2
  exit 1
fi
mkdir -p "$OUTPUT_DIR"

REPO_ROOT_ABS="$(cd "$REPO_ROOT" && pwd)"
BIN_DIR_ABS="$(cd "$BIN_DIR" && pwd)"
OUTPUT_DIR_ABS="$(cd "$OUTPUT_DIR" && pwd)"

for pair in \
  "--repo-root:$REPO_ROOT_ABS" \
  "--bin-dir:$BIN_DIR_ABS" \
  "--output:$OUTPUT_DIR_ABS"; do
  flag="${pair%%:*}"
  val="${pair#*:}"
  if [[ -z "$val" || "$val" == "/" ]]; then
    echo "error: resolved $flag cannot be empty or '/': '$val'" >&2
    exit 1
  fi
done

CORE_SRC_DIR="$REPO_ROOT_ABS/Sources/NotchCore"
APP_SRC_DIR="$REPO_ROOT_ABS/Sources/NotchHubApp"
if [[ ! -d "$CORE_SRC_DIR" ]]; then
  echo "error: missing NotchCore sources directory: $CORE_SRC_DIR" >&2
  exit 1
fi
if [[ ! -d "$APP_SRC_DIR" ]]; then
  echo "error: missing NotchHubApp sources directory: $APP_SRC_DIR" >&2
  exit 1
fi

TOOL="$(xcrun --find appintentsmetadataprocessor)"
if [[ -z "$TOOL" || ! -x "$TOOL" ]]; then
  echo "error: appintentsmetadataprocessor not found via xcrun" >&2
  exit 1
fi
SDK="$(xcrun --show-sdk-path)"
if [[ -z "$SDK" || ! -d "$SDK" ]]; then
  echo "error: macOS SDK not found via xcrun --show-sdk-path" >&2
  exit 1
fi
TOOLCHAIN="$(cd "$(dirname "$TOOL")/../.." && pwd)"
if [[ -z "$TOOLCHAIN" || ! -d "$TOOLCHAIN" ]]; then
  echo "error: failed to resolve toolchain directory from $TOOL" >&2
  exit 1
fi
XCODE_VERSION="$(xcodebuild -version | awk '/Build version/{print $3}')"
if [[ -z "$XCODE_VERSION" ]]; then
  echo "error: failed to determine Xcode build version" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

collect_release_const_values() {
  local module_name="$1"
  local out_list="$2"
  local found_files=()

  local swiftbuild_release_dir="$REPO_ROOT_ABS/.build/out/Intermediates.noindex/NotchHub.build/Release"
  if [[ -d "$swiftbuild_release_dir" ]]; then
    while IFS= read -r -d '' build_dir; do
      while IFS= read -r -d '' cv_file; do
        found_files+=("$cv_file")
      done < <(find "$build_dir" -type f -name '*.swiftconstvalues' -print0)
    done < <(find "$swiftbuild_release_dir" -maxdepth 1 -type d -name "${module_name}*.build" -print0)
  fi

  local bin_dir_base_lower
  bin_dir_base_lower="$(basename "$BIN_DIR_ABS" | tr '[:upper:]' '[:lower:]')"
  local native_module_build_dir="$BIN_DIR_ABS/${module_name}.build"
  if [[ "$bin_dir_base_lower" != "debug" && -d "$native_module_build_dir" ]]; then
    while IFS= read -r -d '' cv_file; do
      found_files+=("$cv_file")
    done < <(find "$native_module_build_dir" -type f -name '*.swiftconstvalues' -print0)
  fi

  : > "$out_list"
  if [[ "${#found_files[@]}" -gt 0 ]]; then
    printf '%s\n' "${found_files[@]}" | sort -u > "$out_list"
  fi
}

CORE_SOURCES_LIST="$TMP_DIR/notchcore-sources.list"
APP_SOURCES_LIST="$TMP_DIR/notchhubapp-sources.list"
find "$CORE_SRC_DIR" -type f -name '*.swift' | sort > "$CORE_SOURCES_LIST"
find "$APP_SRC_DIR" -maxdepth 1 -type f -name '*.swift' | sort > "$APP_SOURCES_LIST"

if [[ ! -s "$CORE_SOURCES_LIST" ]]; then
  echo "error: no Swift source files found in $CORE_SRC_DIR" >&2
  exit 1
fi
if [[ ! -s "$APP_SOURCES_LIST" ]]; then
  echo "error: no Swift source files found in $APP_SRC_DIR" >&2
  exit 1
fi

CORE_CONST_LIST="$TMP_DIR/notchcore-const-vals.list"
APP_CONST_LIST="$TMP_DIR/notchhubapp-const-vals.list"
collect_release_const_values "NotchCore" "$CORE_CONST_LIST"
collect_release_const_values "NotchHubApp" "$APP_CONST_LIST"

# Classic SwiftPM builds may not emit .swiftconstvalues; fall back to generating them in TMP_DIR.
if [[ ! -s "$CORE_CONST_LIST" ]]; then
  PROTOCOLS_SRC="$TOOLCHAIN/usr/share/swift/SwiftConstantValues/AppIntents.json"
  if [[ ! -f "$PROTOCOLS_SRC" ]]; then
    echo "error: missing AppIntents const-value protocol list: $PROTOCOLS_SRC" >&2
    exit 1
  fi
  PROTOCOLS_FLAT="$TMP_DIR/appintents-protocols.json"
  python3 - "$PROTOCOLS_SRC" "$PROTOCOLS_FLAT" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)
protos = data.get("constValueProtocols") if isinstance(data, dict) else data
if not isinstance(protos, list) or not protos or not all(isinstance(p, str) for p in protos):
    raise SystemExit(f"error: unexpected format in {sys.argv[1]}")
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    json.dump(protos, fh)
PY

  PACKAGE_NAME="$(python3 - "$REPO_ROOT_ABS" <<'PY'
import os
import re
import sys

base = os.path.basename(os.path.abspath(sys.argv[1]))
pkg = re.sub(r"[^A-Za-z0-9]+", "_", base).strip("_").lower()
if not pkg:
    raise SystemExit("error: failed to derive Swift package name from repo root")
print(pkg)
PY
)"

  CORE_SWIFT_FILES=()
  while IFS= read -r src_file; do
    CORE_SWIFT_FILES+=("$src_file")
  done < "$CORE_SOURCES_LIST"

  FALLBACK_CONST_FILE="$TMP_DIR/NotchCore-fallback.swiftconstvalues"
  xcrun swiftc \
    -typecheck \
    -wmo \
    -parse-as-library \
    -swift-version 6 \
    -enable-upcoming-feature ExistentialAny \
    -package-name "$PACKAGE_NAME" \
    -module-name NotchCore \
    -sdk "$SDK" \
    -target arm64-apple-macos26.0 \
    -I "$BIN_DIR_ABS" \
    -emit-const-values \
    -emit-const-values-path "$FALLBACK_CONST_FILE" \
    -const-gather-protocols-list "$PROTOCOLS_FLAT" \
    "${CORE_SWIFT_FILES[@]}"

  if [[ ! -s "$FALLBACK_CONST_FILE" ]]; then
    echo "error: fallback swiftc did not emit $FALLBACK_CONST_FILE" >&2
    exit 1
  fi
  printf '%s\n' "$FALLBACK_CONST_FILE" > "$CORE_CONST_LIST"
fi

if [[ ! -s "$APP_CONST_LIST" ]]; then
  EMPTY_APP_CONST="$TMP_DIR/NotchHubApp-empty.swiftconstvalues"
  printf '[]\n' > "$EMPTY_APP_CONST"
  printf '%s\n' "$EMPTY_APP_CONST" > "$APP_CONST_LIST"
fi

CORE_META_OUT="$TMP_DIR/CoreMeta"
"$TOOL" \
  --output "$CORE_META_OUT" \
  --toolchain-dir "$TOOLCHAIN" \
  --module-name NotchCore \
  --sdk-root "$SDK" \
  --xcode-version "$XCODE_VERSION" \
  --platform-family macOS \
  --deployment-target 26.0 \
  --target-triple arm64-apple-macos26.0 \
  --source-file-list "$CORE_SOURCES_LIST" \
  --swift-const-vals-list "$CORE_CONST_LIST" \
  --force

CORE_ACTIONSDATA="$CORE_META_OUT/Metadata.appintents/extract.actionsdata"
if [[ ! -f "$CORE_ACTIONSDATA" ]]; then
  echo "error: NotchCore metadata extraction did not produce $CORE_ACTIONSDATA" >&2
  exit 1
fi

STATIC_META_LIST="$TMP_DIR/static-metadata-files.list"
printf '%s\n' "$CORE_ACTIONSDATA" > "$STATIC_META_LIST"

"$TOOL" \
  --output "$OUTPUT_DIR_ABS" \
  --toolchain-dir "$TOOLCHAIN" \
  --module-name NotchHubApp \
  --sdk-root "$SDK" \
  --xcode-version "$XCODE_VERSION" \
  --platform-family macOS \
  --deployment-target 26.0 \
  --target-triple arm64-apple-macos26.0 \
  --source-file-list "$APP_SOURCES_LIST" \
  --swift-const-vals-list "$APP_CONST_LIST" \
  --static-metadata-file-list "$STATIC_META_LIST" \
  --force

METADATA_DIR="$OUTPUT_DIR_ABS/Metadata.appintents"
ACTIONSDATA_PATH="$METADATA_DIR/extract.actionsdata"
VERSION_JSON_PATH="$METADATA_DIR/version.json"

python3 - "$ACTIONSDATA_PATH" "$VERSION_JSON_PATH" <<'PY'
import json
import os
import sys

actionsdata_path, version_json_path = sys.argv[1], sys.argv[2]
for path in (actionsdata_path, version_json_path):
    if not os.path.isfile(path):
        raise SystemExit(f"error: missing extracted App Intents file: {path}")

with open(version_json_path, "r", encoding="utf-8") as fh:
    version_data = json.load(fh)
if not isinstance(version_data, dict) or not version_data:
    raise SystemExit(f"error: invalid or empty version.json: {version_json_path}")

with open(actionsdata_path, "r", encoding="utf-8") as fh:
    data = json.load(fh)
if not isinstance(data, dict):
    raise SystemExit(f"error: expected JSON object in {actionsdata_path}")


def extract_identifiers(section):
    if isinstance(section, dict):
        return set(section.keys())
    if isinstance(section, list):
        ids = set()
        for item in section:
            if isinstance(item, dict):
                ident = item.get("identifier")
                if isinstance(ident, str):
                    ids.add(ident)
            elif isinstance(item, str):
                ids.add(item)
        return ids
    return set()


expected = {
    "actions": {"NotchFocusFilterIntent"},
    "entities": {"FocusPluginEntity"},
    "enums": {"FocusFilterCategory", "FocusFilterContext"},
    "queries": {"FocusPluginQuery"},
}

missing = {}
for key, required_ids in expected.items():
    present_ids = extract_identifiers(data.get(key))
    diff = sorted(required_ids - present_ids)
    if diff:
        missing[key] = diff

if missing:
    raise SystemExit(f"error: extract.actionsdata missing expected App Intents symbols: {missing}")
PY

echo "Extracted and validated App Intents metadata at $METADATA_DIR"
