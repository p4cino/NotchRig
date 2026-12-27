#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_NAME="SampleExternalPlugin"
BUNDLE_DIR="${SCRIPT_DIR}/${PLUGIN_NAME}.notchplugin"
INSTALL_DIR="${HOME}/Library/Application Support/NotchHub/ExternalPlugins"

cd "${SCRIPT_DIR}"
swift build -c release --arch arm64

rm -rf "${BUNDLE_DIR}"
mkdir -p "${BUNDLE_DIR}"

cp "${SCRIPT_DIR}/manifest.json" "${BUNDLE_DIR}/manifest.json"
cp "${SCRIPT_DIR}/.build/release/${PLUGIN_NAME}" "${BUNDLE_DIR}/${PLUGIN_NAME}"
chmod 755 "${BUNDLE_DIR}/${PLUGIN_NAME}"

cat <<EOF
Built ${BUNDLE_DIR}

To install:
  mkdir -p "${INSTALL_DIR}"
  rm -rf "${INSTALL_DIR}/${PLUGIN_NAME}.notchplugin"
  cp -R "${BUNDLE_DIR}" "${INSTALL_DIR}/${PLUGIN_NAME}.notchplugin"

Then open Notch Hub › Settings › Plugins › External Plugins, click Rescan,
and click "Trust & Enable…" to approve its SHA-256 digest.
EOF
