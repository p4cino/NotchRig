#!/usr/bin/env python3
"""Render and validate the Homebrew Cask manifest for NotchRig."""

from __future__ import annotations

import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from release_metadata import (  # noqa: E402
    DEFAULT_REPO,
    REPO_RE,
    parse_release_tag,
    validate_sha256,
)

DEFAULT_OUTPUT = "Packaging/Homebrew/Casks/notchrig.rb"


def validate_repo(repo: str) -> str:
    """Validate GitHub owner/name repository slug."""
    if not REPO_RE.fullmatch(repo):
        raise ValueError(f"Invalid repository slug {repo!r}; expected owner/repo.")
    return repo


def compute_file_sha256(path: Path) -> str:
    """Compute lowercase hexadecimal SHA-256 digest for a file."""
    if not path.is_file():
        raise FileNotFoundError(f"DMG file does not exist: {path}")
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def render_cask_manifest(short_version: str, sha256: str, repo: str) -> str:
    """Render deterministic Homebrew Cask Ruby manifest."""
    return (
        'cask "notchrig" do\n'
        '  arch arm: "arm64"\n'
        "\n"
        f'  version "{short_version}"\n'
        "  # Updated automatically by Scripts/update_cask.py during stable releases.\n"
        f'  sha256 "{sha256}"\n'
        "\n"
        f'  url "https://github.com/{repo}/releases/download/v#{{version}}/NotchRig-#{{version}}-#{{arch}}.dmg"\n'
        '  name "NotchRig"\n'
        '  desc "Open-source macOS notch utility rig with Live Activities and plugins"\n'
        f'  homepage "https://github.com/{repo}"\n'
        "\n"
        "  livecheck do\n"
        "    url :url\n"
        "    strategy :github_latest\n"
        "  end\n"
        "\n"
        "  auto_updates true\n"
        "  depends_on arch: :arm64\n"
        '  depends_on macos: ">= :tahoe"\n'
        "\n"
        '  app "NotchRig.app"\n'
        "\n"
        "  zap trash: [\n"
        '    "~/Library/Application Support/NotchRig",\n'
        '    "~/Library/Application Support/dev.notchrig.NotchRig",\n'
        '    "~/Library/Caches/NotchRig",\n'
        '    "~/Library/Caches/dev.notchrig.NotchRig",\n'
        '    "~/Library/HTTPStorages/dev.notchrig.NotchRig",\n'
        '    "~/Library/Preferences/dev.notchrig.NotchRig.plist",\n'
        '    "~/Library/Saved Application State/dev.notchrig.NotchRig.savedState",\n'
        "  ]\n"
        "end\n"
    )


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


def verify_ruby_syntax(path: Path) -> None:
    """Run `ruby -c` syntax verification when Ruby is available."""
    ruby_bin = shutil.which("ruby")
    if not ruby_bin:
        return
    result = subprocess.run(
        [ruby_bin, "-c", str(path)],
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        details = (result.stderr or result.stdout).strip()
        raise RuntimeError(f"Ruby syntax verification failed for {path}: {details}")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Update the NotchRig Homebrew Cask manifest."
    )
    parser.add_argument(
        "--version",
        required=True,
        help="Release version or tag (e.g. 0.1.0 or v0.1.0).",
    )
    digest_group = parser.add_mutually_exclusive_group(required=True)
    digest_group.add_argument(
        "--sha256",
        help="64-character SHA-256 hex digest of the DMG.",
    )
    digest_group.add_argument(
        "--dmg",
        type=Path,
        help="Path to the DMG file whose SHA-256 will be computed.",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=Path(DEFAULT_OUTPUT),
        help=f"Output cask file path (default: {DEFAULT_OUTPUT}).",
    )
    parser.add_argument(
        "--repo",
        default=DEFAULT_REPO,
        help=f"GitHub repository slug owner/repo (default: {DEFAULT_REPO}).",
    )
    parser.add_argument(
        "--allow-prerelease",
        action="store_true",
        help="Allow rendering a cask for a prerelease version.",
    )
    parser.add_argument(
        "--allow-placeholder",
        action="store_true",
        help="Allow an all-zero placeholder SHA-256 digest.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        repo = validate_repo(args.repo)
        meta = parse_release_tag(args.version)
        if meta.is_prerelease and not args.allow_prerelease:
            raise ValueError(
                f"Refusing to update Homebrew Cask for prerelease version {meta.raw_tag!r} "
                "without --allow-prerelease."
            )

        raw_digest = (
            args.sha256
            if args.sha256 is not None
            else compute_file_sha256(args.dmg)
        )
        digest = validate_sha256(raw_digest, allow_placeholder=args.allow_placeholder)
        rendered = render_cask_manifest(meta.short_version, digest, repo)
        write_atomic(args.output, rendered)
        verify_ruby_syntax(args.output)
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
