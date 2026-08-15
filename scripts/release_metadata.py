#!/usr/bin/env python3
"""Validate Bedit release versions, targets, artifacts, and checksums."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys
import tomllib

ROOT = Path(__file__).resolve().parent.parent
RELEASE_TARGETS = (
    {
        "target": "x86_64-unknown-linux-gnu",
        "runner": "ubuntu-24.04",
        "package_target": "linux-x86_64",
        "artifact": "bedit-linux-x86_64.tar.gz",
        "native": True,
    },
    {
        "target": "aarch64-unknown-linux-gnu",
        "runner": "ubuntu-24.04-arm",
        "package_target": "linux-aarch64",
        "artifact": "bedit-linux-aarch64.tar.gz",
        "native": True,
    },
    {
        "target": "x86_64-apple-darwin",
        "runner": "macos-15-intel",
        "package_target": "macos-x86_64",
        "artifact": "bedit-macos-x86_64.tar.gz",
        "native": True,
    },
    {
        "target": "aarch64-apple-darwin",
        "runner": "macos-15",
        "package_target": "macos-arm64",
        "artifact": "bedit-macos-arm64.tar.gz",
        "native": True,
    },
)
ARTIFACTS = tuple(row["artifact"] for row in RELEASE_TARGETS)


def cargo_version() -> str:
    with (ROOT / "Cargo.toml").open("rb") as handle:
        return str(tomllib.load(handle)["package"]["version"])


def check_tag(tag: str) -> None:
    version = cargo_version()
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?", tag):
        raise SystemExit(f"release tag must have the form vX.Y.Z: {tag}")
    if tag != f"v{version}":
        raise SystemExit(f"release tag {tag} does not match Cargo.toml version {version}")


def write_checksums(dist: Path) -> None:
    missing = [name for name in ARTIFACTS if not (dist / name).is_file()]
    if missing:
        raise SystemExit("missing required release artifact: " + ", ".join(missing))
    lines = []
    for name in sorted(ARTIFACTS):
        digest = hashlib.sha256((dist / name).read_bytes()).hexdigest()
        lines.append(f"{digest}  {name}\n")
    (dist / "SHA256SUMS").write_text("".join(lines), encoding="utf-8")


def verify_dist(dist: Path) -> None:
    missing = [name for name in (*ARTIFACTS, "SHA256SUMS") if not (dist / name).is_file()]
    if missing:
        raise SystemExit("missing required release artifact: " + ", ".join(missing))
    expected = {}
    for line in (dist / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
        parts = line.split("  ", 1)
        if len(parts) != 2 or not re.fullmatch(r"[0-9a-f]{64}", parts[0]):
            raise SystemExit(f"malformed SHA256SUMS line: {line}")
        if parts[1] in expected:
            raise SystemExit(f"duplicate SHA256SUMS entry: {parts[1]}")
        expected[parts[1]] = parts[0]
    if set(expected) != set(ARTIFACTS):
        raise SystemExit("SHA256SUMS does not contain exactly the required release artifacts")
    for name, digest in expected.items():
        actual = hashlib.sha256((dist / name).read_bytes()).hexdigest()
        if actual != digest:
            raise SystemExit(f"checksum mismatch for {name}")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    tag = commands.add_parser("check-tag")
    tag.add_argument("--tag", required=True)
    commands.add_parser("matrix")
    for name in ("checksums", "verify-dist"):
        command = commands.add_parser(name)
        command.add_argument("--dist", type=Path, required=True)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if args.command == "check-tag":
        check_tag(args.tag)
        print(f"{args.tag} matches Cargo.toml")
    elif args.command == "matrix":
        json.dump({"include": RELEASE_TARGETS}, sys.stdout, separators=(",", ":"))
        print()
    elif args.command == "checksums":
        write_checksums(args.dist)
    elif args.command == "verify-dist":
        verify_dist(args.dist)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
