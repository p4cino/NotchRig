#!/usr/bin/env python3
"""Generate and merge a Sparkle 2 appcast.xml feed for Notch Hub."""

from __future__ import annotations

import argparse
import os
import re
import sys
import tempfile
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from datetime import datetime, timezone
from email.utils import format_datetime, parsedate_to_datetime
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_metadata import (  # noqa: E402
    ReleaseMetadata,
    parse_release_tag,
    validate_ed25519_signature,
    validate_https_url,
)

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC_NS = "http://purl.org/dc/elements/1.1/"

REPO_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\Z")
DOTTED_NUMERIC_VERSION_RE = re.compile(r"^[0-9]+(?:\.[0-9]+){0,2}\Z")
FORBIDDEN_XML_DECL_RE = re.compile(r"<!\s*(?:doctype|entity)\b", re.IGNORECASE)

DEFAULT_REPO = "p4cino/cmw-ai-apple"
DEFAULT_MIN_SYSTEM_VERSION = "26.0"
DEFAULT_MAX_ITEMS = 20


@dataclass(frozen=True)
class AppcastItem:
    """Validated Sparkle appcast item."""

    title: str
    pub_date: str
    bundle_version: str
    short_version: str
    minimum_system_version: str
    channel: str
    release_notes_url: str | None
    dmg_url: str
    ed_signature: str
    length: int
    major: int
    minor: int
    patch: int
    is_prerelease: bool

    @property
    def sort_key(self) -> tuple[int, int, int, int, tuple[int, ...]]:
        stage_offset = 0 if self.is_prerelease else 1
        bundle_tuple = tuple(int(part) for part in self.bundle_version.split("."))
        return (self.major, self.minor, self.patch, stage_offset, bundle_tuple)


def validate_repo(repo: str) -> str:
    """Validate GitHub owner/name repository slug."""
    if not REPO_RE.fullmatch(repo):
        raise ValueError(f"Invalid repository slug {repo!r}; expected owner/repo.")
    return repo


def validate_numeric_version(version: str, label: str) -> str:
    """Validate Apple-style numeric dotted version (1 to 3 dot-separated integers)."""
    if not DOTTED_NUMERIC_VERSION_RE.fullmatch(version):
        raise ValueError(
            f"Invalid {label} {version!r}; expected numeric dotted version (e.g. '26.0' or '1.2.3')."
        )
    return version


def validate_pub_date(pub_date: str) -> str:
    """Validate an RFC 2822 publication date string."""
    try:
        parsed = parsedate_to_datetime(pub_date)
    except (TypeError, ValueError) as exc:
        raise ValueError(f"Invalid RFC 2822 --pub-date {pub_date!r}: {exc}") from exc
    if parsed is None:
        raise ValueError(f"Invalid RFC 2822 --pub-date {pub_date!r}.")
    return pub_date


def default_pub_date() -> str:
    """Return current UTC timestamp formatted as RFC 2822."""
    return format_datetime(datetime.now(timezone.utc), usegmt=True)


def _child_text(parent: ET.Element, tag: str) -> str | None:
    child = parent.find(tag)
    if child is None or child.text is None:
        return None
    text = child.text.strip()
    return text if text else None


def parse_existing_appcast(path: Path) -> list[AppcastItem]:
    """Safely parse and validate items from an existing Sparkle appcast.xml."""
    if not path.is_file():
        raise FileNotFoundError(f"Existing appcast file does not exist: {path}")

    raw_xml = path.read_text(encoding="utf-8")
    if FORBIDDEN_XML_DECL_RE.search(raw_xml):
        raise ValueError(
            f"Rejected unsafe XML declaration (DOCTYPE/ENTITY) in {path}."
        )

    root = ET.fromstring(raw_xml)
    channel_el = root.find("channel")
    if channel_el is None:
        raise ValueError(f"Existing appcast {path} is missing <channel>.")

    items: list[AppcastItem] = []
    for item_el in channel_el.findall("item"):
        short_version_raw = _child_text(
            item_el, f"{{{SPARKLE_NS}}}shortVersionString"
        )
        if short_version_raw is None:
            raise ValueError("Existing appcast <item> missing <sparkle:shortVersionString>.")
        meta: ReleaseMetadata = parse_release_tag(short_version_raw)

        bundle_version_raw = _child_text(item_el, f"{{{SPARKLE_NS}}}version")
        if bundle_version_raw is None:
            raise ValueError("Existing appcast <item> missing <sparkle:version>.")
        bundle_version = validate_numeric_version(
            bundle_version_raw, "sparkle:version"
        )

        channel_text = _child_text(item_el, f"{{{SPARKLE_NS}}}channel")
        if channel_text is not None and channel_text != "beta":
            raise ValueError(
                f"Existing appcast <item> has invalid <sparkle:channel> {channel_text!r}; only 'beta' is allowed."
            )
        channel = "beta" if (channel_text == "beta" or meta.is_prerelease) else "stable"

        min_sys_raw = _child_text(
            item_el, f"{{{SPARKLE_NS}}}minimumSystemVersion"
        )
        min_sys = (
            validate_numeric_version(min_sys_raw, "sparkle:minimumSystemVersion")
            if min_sys_raw is not None
            else DEFAULT_MIN_SYSTEM_VERSION
        )

        release_notes_raw = _child_text(
            item_el, f"{{{SPARKLE_NS}}}releaseNotesLink"
        )
        release_notes_url = (
            validate_https_url(release_notes_raw, label="sparkle:releaseNotesLink")
            if release_notes_raw is not None
            else None
        )

        pub_date_raw = _child_text(item_el, "pubDate")
        pub_date = (
            validate_pub_date(pub_date_raw)
            if pub_date_raw is not None
            else default_pub_date()
        )

        title = _child_text(item_el, "title") or f"Notch Hub {meta.short_version}"

        enclosure = item_el.find("enclosure")
        if enclosure is None:
            raise ValueError("Existing appcast <item> missing <enclosure>.")

        dmg_url_raw = enclosure.get("url")
        if not dmg_url_raw:
            raise ValueError("Existing appcast <enclosure> missing 'url' attribute.")
        dmg_url = validate_https_url(dmg_url_raw, label="enclosure url")

        ed_sig_raw = enclosure.get(f"{{{SPARKLE_NS}}}edSignature")
        if not ed_sig_raw:
            raise ValueError(
                "Existing appcast <enclosure> missing 'sparkle:edSignature' attribute."
            )
        ed_signature = validate_ed25519_signature(ed_sig_raw)

        length_raw = enclosure.get("length")
        if not length_raw:
            raise ValueError("Existing appcast <enclosure> missing 'length' attribute.")
        try:
            length = int(length_raw)
        except ValueError as exc:
            raise ValueError(
                f"Existing appcast <enclosure> has invalid length {length_raw!r}."
            ) from exc
        if length <= 0:
            raise ValueError(
                f"Existing appcast <enclosure> length must be > 0, got {length}."
            )

        items.append(
            AppcastItem(
                title=title,
                pub_date=pub_date,
                bundle_version=bundle_version,
                short_version=meta.short_version,
                minimum_system_version=min_sys,
                channel=channel,
                release_notes_url=release_notes_url,
                dmg_url=dmg_url,
                ed_signature=ed_signature,
                length=length,
                major=meta.major,
                minor=meta.minor,
                patch=meta.patch,
                is_prerelease=meta.is_prerelease,
            )
        )

    return items


def merge_and_trim_items(
    existing_items: list[AppcastItem],
    new_item: AppcastItem,
    max_items: int,
) -> list[AppcastItem]:
    """Deduplicate, sort newest-first, and trim while preserving newest stable and beta items."""
    filtered: list[AppcastItem] = [
        item
        for item in existing_items
        if item.bundle_version != new_item.bundle_version
        and item.short_version != new_item.short_version
    ]

    # Deduplicate any overlapping entries inside existing_items after sorting newest-first.
    combined = sorted([new_item, *filtered], key=lambda item: item.sort_key, reverse=True)
    deduped: list[AppcastItem] = []
    seen_bundle_versions: set[str] = set()
    seen_short_versions: set[str] = set()
    for item in combined:
        if (
            item.bundle_version in seen_bundle_versions
            or item.short_version in seen_short_versions
        ):
            continue
        seen_bundle_versions.add(item.bundle_version)
        seen_short_versions.add(item.short_version)
        deduped.append(item)

    if len(deduped) <= max_items:
        return deduped

    newest_stable_idx = next(
        (idx for idx, item in enumerate(deduped) if item.channel == "stable"), None
    )
    newest_beta_idx = next(
        (idx for idx, item in enumerate(deduped) if item.channel == "beta"), None
    )

    keep_indices: set[int] = set()
    if newest_stable_idx is not None:
        keep_indices.add(newest_stable_idx)
    if newest_beta_idx is not None:
        keep_indices.add(newest_beta_idx)

    for idx in range(len(deduped)):
        if len(keep_indices) >= max_items:
            break
        keep_indices.add(idx)

    return [deduped[idx] for idx in sorted(keep_indices)]


def render_appcast_xml(items: list[AppcastItem], repo: str) -> str:
    """Render escaped Sparkle 2 appcast XML and validate it by re-parsing."""
    channel_link = f"https://github.com/{repo}"
    lines = [
        '<?xml version="1.0" encoding="utf-8"?>',
        (
            '<rss version="2.0" '
            f'xmlns:sparkle="{SPARKLE_NS}" '
            f'xmlns:dc="{DC_NS}">'
        ),
        "  <channel>",
        "    <title>Notch Hub</title>",
        f"    <link>{escape(channel_link)}</link>",
        "    <description>Notch Hub release updates</description>",
        "    <language>en</language>",
    ]

    for item in items:
        lines.extend(
            [
                "    <item>",
                f"      <title>{escape(item.title)}</title>",
                f"      <pubDate>{escape(item.pub_date)}</pubDate>",
                f"      <sparkle:version>{escape(item.bundle_version)}</sparkle:version>",
                f"      <sparkle:shortVersionString>{escape(item.short_version)}</sparkle:shortVersionString>",
                f"      <sparkle:minimumSystemVersion>{escape(item.minimum_system_version)}</sparkle:minimumSystemVersion>",
            ]
        )
        if item.channel == "beta":
            lines.append("      <sparkle:channel>beta</sparkle:channel>")
        if item.release_notes_url is not None:
            lines.append(
                f"      <sparkle:releaseNotesLink>{escape(item.release_notes_url)}</sparkle:releaseNotesLink>"
            )
        lines.append(
            "      <enclosure "
            f"url={quoteattr(item.dmg_url)} "
            f"sparkle:edSignature={quoteattr(item.ed_signature)} "
            f'length={quoteattr(str(item.length))} '
            'type="application/octet-stream" />'
        )
        lines.append("    </item>")

    lines.extend(["  </channel>", "</rss>", ""])
    rendered = "\n".join(lines)

    # Validate generated XML by re-parsing.
    ET.fromstring(rendered)
    return rendered


def write_atomic(output_path: Path, content: str) -> None:
    """Atomically write UTF-8 content to output_path."""
    output_path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            newline="\n",
            dir=output_path.parent,
            prefix=f".{output_path.name}.",
            suffix=".tmp",
            delete=False,
        ) as handle:
            tmp_path = Path(handle.name)
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp_path, 0o644)
        os.replace(tmp_path, output_path)
    except BaseException:
        if tmp_path is not None and tmp_path.exists():
            tmp_path.unlink(missing_ok=True)
        raise


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Generate or update a Sparkle 2 appcast.xml feed."
    )
    parser.add_argument(
        "--tag",
        required=True,
        help="Release tag or version (e.g. v0.1.0 or v0.1.0-beta.1).",
    )
    parser.add_argument(
        "--bundle-version",
        help="Optional CFBundleVersion override (numeric dotted version).",
    )
    parser.add_argument(
        "--dmg-url",
        required=True,
        help="HTTPS download URL for the DMG enclosure.",
    )
    length_group = parser.add_mutually_exclusive_group(required=True)
    length_group.add_argument(
        "--dmg-length",
        type=int,
        help="Byte size of the DMG file (must be > 0).",
    )
    length_group.add_argument(
        "--dmg-path",
        type=Path,
        help="Path to the DMG file whose byte size will be measured.",
    )
    parser.add_argument(
        "--ed-signature",
        required=True,
        help="Base64-encoded 64-byte Ed25519 Sparkle signature.",
    )
    parser.add_argument(
        "--min-system-version",
        default=DEFAULT_MIN_SYSTEM_VERSION,
        help=f"Minimum macOS version (default: {DEFAULT_MIN_SYSTEM_VERSION}).",
    )
    parser.add_argument(
        "--release-notes-url",
        help="Optional HTTPS URL to release notes.",
    )
    parser.add_argument(
        "--pub-date",
        help="Optional RFC 2822 UTC publication date string.",
    )
    parser.add_argument(
        "--existing",
        type=Path,
        help="Optional path to an existing appcast.xml to merge with.",
    )
    parser.add_argument(
        "--max-items",
        type=int,
        default=DEFAULT_MAX_ITEMS,
        help=f"Maximum items to retain when trimming (minimum 1, default: {DEFAULT_MAX_ITEMS}).",
    )
    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="Output appcast.xml file path.",
    )
    parser.add_argument(
        "--repo",
        default=DEFAULT_REPO,
        help=f"GitHub repository slug owner/repo (default: {DEFAULT_REPO}).",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        if args.max_items < 1:
            raise ValueError(f"--max-items must be at least 1, got {args.max_items}.")

        repo = validate_repo(args.repo)
        meta = parse_release_tag(args.tag)

        bundle_version = (
            validate_numeric_version(args.bundle_version, "--bundle-version")
            if args.bundle_version is not None
            else validate_numeric_version(meta.bundle_version, "bundle_version")
        )
        dmg_url = validate_https_url(args.dmg_url, label="--dmg-url")
        ed_signature = validate_ed25519_signature(args.ed_signature)
        min_system_version = validate_numeric_version(
            args.min_system_version, "--min-system-version"
        )
        release_notes_url = (
            validate_https_url(args.release_notes_url, label="--release-notes-url")
            if args.release_notes_url is not None
            else None
        )
        pub_date = (
            validate_pub_date(args.pub_date)
            if args.pub_date is not None
            else default_pub_date()
        )

        if args.dmg_length is not None:
            dmg_length = args.dmg_length
        else:
            if not args.dmg_path.is_file():
                raise FileNotFoundError(f"DMG file does not exist: {args.dmg_path}")
            dmg_length = args.dmg_path.stat().st_size

        if dmg_length <= 0:
            raise ValueError(f"DMG length must be > 0, got {dmg_length}.")

        new_item = AppcastItem(
            title=f"Notch Hub {meta.short_version}",
            pub_date=pub_date,
            bundle_version=bundle_version,
            short_version=meta.short_version,
            minimum_system_version=min_system_version,
            channel=meta.channel,
            release_notes_url=release_notes_url,
            dmg_url=dmg_url,
            ed_signature=ed_signature,
            length=dmg_length,
            major=meta.major,
            minor=meta.minor,
            patch=meta.patch,
            is_prerelease=meta.is_prerelease,
        )

        existing_items = (
            parse_existing_appcast(args.existing) if args.existing is not None else []
        )
        merged_items = merge_and_trim_items(existing_items, new_item, args.max_items)
        rendered = render_appcast_xml(merged_items, repo)
        write_atomic(args.output, rendered)
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
