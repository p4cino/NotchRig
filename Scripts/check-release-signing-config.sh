#!/usr/bin/env bash
set +x
set -euo pipefail

# Validates the optional Apple Developer ID signing and notarization configuration.
# - All 0 secrets set: outputs `has_apple_signing=false` (unsigned/ad-hoc release).
# - All 6 secrets set: outputs `has_apple_signing=true` (signed & notarized release).
# - Partial (1-5 set): fails loudly naming only the missing secret variable names.
#
# Secret values are never printed.

REQUIRED_SECRETS=(
  APPLE_DEVELOPER_ID_CERT_P12_BASE64
  APPLE_DEVELOPER_ID_CERT_PASSWORD
  APPLE_SIGNING_IDENTITY
  APPLE_NOTARY_KEY_BASE64
  APPLE_NOTARY_KEY_ID
  APPLE_NOTARY_ISSUER_ID
)

emit_error() {
  local message="$1"
  if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
    printf '::error::%s\n' "$message" >&2
  else
    printf 'error: %s\n' "$message" >&2
  fi
}

is_secret_set() {
  local name="$1"
  local value="${!name:-}"
  if [[ "$name" == "APPLE_DEVELOPER_ID_CERT_PASSWORD" ]]; then
    [[ -n "$value" ]]
  else
    local trimmed
    trimmed="$(printf '%s' "$value" | tr -d '[:space:]')"
    [[ -n "$trimmed" ]]
  fi
}

set_count=0
missing=()

for secret_name in "${REQUIRED_SECRETS[@]}"; do
  if is_secret_set "$secret_name"; then
    set_count=$((set_count + 1))
  else
    missing+=("$secret_name")
  fi
done

total="${#REQUIRED_SECRETS[@]}"

if [[ "$set_count" -eq 0 ]]; then
  printf 'has_apple_signing=false\n'
  exit 0
fi

if [[ "$set_count" -lt "$total" ]]; then
  missing_list=""
  for name in "${missing[@]}"; do
    if [[ -z "$missing_list" ]]; then
      missing_list="$name"
    else
      missing_list="${missing_list}, ${name}"
    fi
  done
  emit_error "Incomplete Apple Developer ID signing/notarization configuration (${set_count} of ${total} secrets set). Provide all ${total} secrets or leave all ${total} unset for unsigned/ad-hoc builds. Missing: ${missing_list}"
  exit 1
fi

trimmed_identity="$(printf '%s' "${APPLE_SIGNING_IDENTITY:-}" | tr -d '[:space:]')"
if [[ "$trimmed_identity" == "-" ]]; then
  emit_error "APPLE_SIGNING_IDENTITY must be a Developer ID signing identity, not '-' (ad-hoc)."
  exit 1
fi

printf 'has_apple_signing=true\n'
