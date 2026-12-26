#!/usr/bin/env python3
"""Render Packaging/Info.plist.template safely using plistlib."""

from __future__ import annotations

import argparse
from pathlib import Path
import plistlib
import re
import sys

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from release_metadata import (  # noqa: E402
    DEFAULT_FEED_URL,
    parse_release_tag,
    validate_ed25519_public_key,
    validate_https_url,
)

_BUILD_NUMBER_RE = re.compile(
    r"^(0|[1-9][0-9]*)(?:\.(0|[1-9][0-9]*)){0,2}\Z", re.ASCII
)


def _validate_build_number(value: str) -> str:
    if not value or any(ord(c) < 0x20 or ord(c) == 0x7F or c.isspace() for c in value):
        raise ValueError("Build number must not be empty or contain whitespace/control characters")
    if not _BUILD_NUMBER_RE.fullmatch(value):
        raise ValueError(
            f"Invalid build number {value!r}; expected 1 to 3 dot-separated integers without leading zeros"
        )
    return value


def render_info_plist(
    *,
    template_path: Path,
    output_path: Path,
    version: str,
    build_number: str | None = None,
    feed_url: str = DEFAULT_FEED_URL,
    public_ed_key: str = "",
) -> None:
    meta = parse_release_tag(version)
    resolved_build = (
        _validate_build_number(build_number)
        if build_number is not None
        else meta.bundle_version
    )
    validated_feed_url = validate_https_url(feed_url, label="Feed URL")
    validated_ed_key = (
        validate_ed25519_public_key(public_ed_key) if public_ed_key != "" else ""
    )

    with template_path.open("rb") as fh:
        plist = plistlib.load(fh)

    if not isinstance(plist, dict):
        raise ValueError(f"Template plist must be a dictionary: {template_path}")

    plist["CFBundleShortVersionString"] = meta.short_version
    plist["CFBundleVersion"] = resolved_build
    plist["SUFeedURL"] = validated_feed_url
    plist["SUPublicEDKey"] = validated_ed_key
    plist["SUEnableSystemProfiling"] = False
    plist["LSUIElement"] = True
    plist["LSArchitecturePriority"] = ["arm64"]
    plist["LSMinimumSystemVersion"] = "26.0"

    output_path.parent.mkdir(parents=True, exist_ok=True)
    with output_path.open("wb") as fh:
        plistlib.dump(plist, fh, fmt=plistlib.FMT_XML, sort_keys=True)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Render Info.plist from template for Notch Hub."
    )
    parser.add_argument(
        "--template",
        type=Path,
        default=Path("Packaging/Info.plist.template"),
        help="Path to Info.plist.template",
    )
    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="Output Info.plist path",
    )
    parser.add_argument(
        "--version",
        required=True,
        help="Release version or tag",
    )
    parser.add_argument(
        "--build-number",
        default=None,
        help="Optional CFBundleVersion override",
    )
    parser.add_argument(
        "--feed-url",
        default=DEFAULT_FEED_URL,
        help="Sparkle appcast HTTPS URL",
    )
    parser.add_argument(
        "--public-ed-key",
        default="",
        help="Optional base64 Ed25519 Sparkle public key",
    )
    args = parser.parse_args(argv)

    try:
        render_info_plist(
            template_path=args.template,
            output_path=args.output,
            version=args.version,
            build_number=args.build_number,
            feed_url=args.feed_url,
            public_ed_key=args.public_ed_key,
        )
    except (OSError, ValueError, plistlib.InvalidFileException) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
