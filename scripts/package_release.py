#!/usr/bin/env python3
"""Build one deterministic Bedit GitHub Release archive and SHA256SUMS."""

from __future__ import annotations

import argparse
import gzip
import os
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile

sys.dont_write_bytecode = True
from release_metadata import RELEASE_TARGETS, write_checksums

TARGETS = {row["package_target"]: row["artifact"] for row in RELEASE_TARGETS}
BINARIES = (
    ("bedit-rust", "bedit-rust"), ("bed-rust", "bed-rust"),
    ("bvi-rust", "bvi-rust"), ("bnvim-rust", "bnvim-rust"),
    ("bnano-rust", "bnano-rust"), ("bpico-rust", "bpico-rust"),
    ("bemacs-rust", "bemacs-rust"), ("bedit-ide", "bedit-ide"),
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", required=True, choices=TARGETS)
    parser.add_argument("--binary-dir", required=True, type=Path)
    parser.add_argument("--output", default=Path("dist"), type=Path)
    return parser.parse_args()


def add_tree(archive: tarfile.TarFile, source: Path, arcname: str) -> None:
    info = archive.gettarinfo(str(source), arcname)
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    info.mtime = 0
    if source.is_dir():
        info.mode = 0o755
        archive.addfile(info)
        for child in sorted(source.iterdir(), key=lambda path: path.name):
            add_tree(archive, child, f"{arcname}/{child.name}")
    else:
        with source.open("rb") as handle:
            archive.addfile(info, handle)


def main() -> int:
    args = parse_args()
    root = Path(__file__).resolve().parent.parent
    binaries = [(args.binary_dir / source, packaged) for source, packaged in BINARIES]
    missing = [str(path) for path, _ in binaries if not path.is_file() or not os.access(path, os.X_OK)]
    if missing:
        raise SystemExit("incomplete release payload: " + ", ".join(missing))
    required = [root / "install_bedit.sh", root / "README.txt", root / "INSTALL.md", root / "LICENSE"]
    missing_files = [str(path) for path in required if not path.is_file()]
    if missing_files:
        raise SystemExit("missing release support file: " + ", ".join(missing_files))

    args.output.mkdir(parents=True, exist_ok=True)
    archive_path = args.output / TARGETS[args.target]
    top = archive_path.name.removesuffix(".tar.gz")
    with tempfile.TemporaryDirectory(prefix="bedit-release-") as temporary:
        stage = Path(temporary) / top
        payload = stage / "payload"
        payload.mkdir(parents=True)
        for binary, packaged in binaries:
            shutil.copy2(binary, payload / packaged)
            (payload / packaged).chmod(0o755)
        for source in required:
            shutil.copy2(source, stage / source.name)
        (stage / "install_bedit.sh").chmod(0o755)
        shutil.copytree(root / "man", stage / "man")
        with archive_path.open("wb") as raw:
            with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as compressed:
                with tarfile.open(fileobj=compressed, mode="w", format=tarfile.PAX_FORMAT) as archive:
                    add_tree(archive, stage, top)
    # A single-target CI job cannot create the final four-entry checksum file.
    # Local all-target packaging writes it once the complete set is present.
    if all((args.output / row["artifact"]).is_file() for row in RELEASE_TARGETS):
        write_checksums(args.output)
    print(archive_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
