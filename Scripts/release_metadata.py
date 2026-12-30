#!/usr/bin/env python3
"""Release metadata parsing and validation for NotchRig."""

from __future__ import annotations

import argparse
import base64
import binascii
from dataclasses import asdict, dataclass
import json
import re
import sys
from urllib.parse import urlsplit

REPO_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\Z")
DEFAULT_REPO = "p4cino/NotchRig"
DEFAULT_FEED_URL = (
    f"https://github.com/{DEFAULT_REPO}/releases/download/appcast/appcast.xml"
)

_PRERELEASE_PATTERN = r"[0-9A-Za-z]+(?:\.[0-9A-Za-z]+)*"
_TAG_RE = re.compile(
    rf"^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-({_PRERELEASE_PATTERN}))?\Z",
    re.ASCII,
)
_PRERELEASE_RE = re.compile(rf"^{_PRERELEASE_PATTERN}\Z", re.ASCII)
_DIGITS_RE = re.compile(r"^[0-9]+\Z", re.ASCII)
_SHA256_RE = re.compile(r"^[0-9a-f]{64}\Z", re.ASCII)


@dataclass(frozen=True)
class ReleaseMetadata:
    raw_tag: str
    short_version: str
    bundle_version: str
    major: int
    minor: int
    patch: int
    prerelease: str | None
    channel: str
    is_prerelease: bool
    dmg_filename: str


def _reject_control_or_whitespace(value: str, label: str) -> None:
    if not isinstance(value, str) or not value:
        raise ValueError(f"{label} must be a non-empty string")
    for ch in value:
        code = ord(ch)
        if code < 0x20 or code == 0x7F or ch.isspace():
            raise ValueError(f"{label} must not contain whitespace or control characters")


def compute_bundle_version(
    major: int, minor: int, patch: int, prerelease: str | None
) -> str:
    """Compute a deterministic 3-part Apple-compliant numeric CFBundleVersion."""
    if major < 0 or minor < 0 or patch < 0:
        raise ValueError("Version numbers must be non-negative")

    if prerelease is None:
        stage_offset = 9999
    else:
        _reject_control_or_whitespace(prerelease, "Prerelease")
        if not _PRERELEASE_RE.fullmatch(prerelease):
            raise ValueError(f"Invalid prerelease identifier: {prerelease!r}")
        tokens = prerelease.split(".")
        stage_token = tokens[0].lower()
        if stage_token in ("alpha", "a"):
            base = 1000
        elif stage_token in ("beta", "b"):
            base = 4000
        elif stage_token == "rc":
            base = 7000
        else:
            base = 500

        num = 0
        for token in tokens[1:]:
            if _DIGITS_RE.fullmatch(token):
                num = min(max(int(token), 0), 999)
                break
        stage_offset = base + num

    return f"{major}.{minor}.{patch * 10000 + stage_offset}"


def parse_release_tag(tag: str) -> ReleaseMetadata:
    """Parse and validate a semantic version or release tag."""
    _reject_control_or_whitespace(tag, "Release tag")
    match = _TAG_RE.fullmatch(tag)
    if match is None:
        raise ValueError(f"Invalid release tag: {tag!r}")

    major = int(match.group(1))
    minor = int(match.group(2))
    patch = int(match.group(3))
    prerelease = match.group(4)

    short_version = f"{major}.{minor}.{patch}"
    if prerelease is not None:
        short_version = f"{short_version}-{prerelease}"

    bundle_version = compute_bundle_version(major, minor, patch, prerelease)
    is_prerelease = prerelease is not None
    channel = "beta" if is_prerelease else "stable"

    return ReleaseMetadata(
        raw_tag=f"v{short_version}",
        short_version=short_version,
        bundle_version=bundle_version,
        major=major,
        minor=minor,
        patch=patch,
        prerelease=prerelease,
        channel=channel,
        is_prerelease=is_prerelease,
        dmg_filename=f"NotchRig-{short_version}-arm64.dmg",
    )


def validate_https_url(url: str, label: str = "URL") -> str:
    """Validate that a string is a clean HTTPS URL with a non-empty host."""
    _reject_control_or_whitespace(url, label)
    parsed = urlsplit(url)
    if parsed.scheme != "https" or not parsed.netloc or not parsed.hostname:
        raise ValueError(f"{label} must be a valid https:// URL with a host")
    return url


def _validate_base64_bytes(value: str, expected_len: int, label: str) -> str:
    _reject_control_or_whitespace(value, label)
    try:
        decoded = base64.b64decode(value.encode("ascii"), validate=True)
    except (UnicodeEncodeError, binascii.Error, ValueError) as exc:
        raise ValueError(f"{label} must be valid strict base64") from exc
    if len(decoded) != expected_len:
        raise ValueError(
            f"{label} must decode to exactly {expected_len} bytes (got {len(decoded)})"
        )
    return value


def validate_ed25519_public_key(key: str) -> str:
    """Validate a strict base64-encoded 32-byte Ed25519 public key."""
    return _validate_base64_bytes(key, 32, "Ed25519 public key")


def validate_ed25519_signature(sig: str) -> str:
    """Validate a strict base64-encoded 64-byte Ed25519 signature."""
    return _validate_base64_bytes(sig, 64, "Ed25519 signature")


def validate_sha256(digest: str, *, allow_placeholder: bool = False) -> str:
    """Validate a lowercase 64-character hexadecimal SHA-256 digest."""
    _reject_control_or_whitespace(digest, "SHA-256 digest")
    if not _SHA256_RE.fullmatch(digest):
        raise ValueError("SHA-256 digest must be 64 lowercase hexadecimal characters")
    if not allow_placeholder and digest == "0" * 64:
        raise ValueError("SHA-256 digest must not be the all-zeros placeholder")
    return digest


def _format_github_output(meta: ReleaseMetadata) -> str:
    fields = [
        ("raw_tag", meta.raw_tag),
        ("short_version", meta.short_version),
        ("bundle_version", meta.bundle_version),
        ("major", str(meta.major)),
        ("minor", str(meta.minor)),
        ("patch", str(meta.patch)),
        ("prerelease", meta.prerelease or ""),
        ("channel", meta.channel),
        ("is_prerelease", "true" if meta.is_prerelease else "false"),
        ("dmg_filename", meta.dmg_filename),
    ]
    return "\n".join(f"{key}={value}" for key, value in fields)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Parse and validate NotchRig release tag metadata."
    )
    parser.add_argument("--tag", required=True, help="Release tag or semver string")
    parser.add_argument(
        "--format",
        choices=("json", "github-output"),
        default="json",
        help="Output format (default: json)",
    )
    args = parser.parse_args(argv)

    try:
        meta = parse_release_tag(args.tag)
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    if args.format == "github-output":
        print(_format_github_output(meta))
    else:
        print(json.dumps(asdict(meta), indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
