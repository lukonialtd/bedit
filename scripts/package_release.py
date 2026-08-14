#!/usr/bin/env python3
"""Build one deterministic Bedit GitHub Release archive and SHA256SUMS."""

from __future__ import annotations

import argparse
import gzip
import hashlib
import os
from pathlib import Path
import shutil
import tarfile
import tempfile

TARGETS = {
    "linux-x86_64": "bedit-linux-x86_64.tar.gz",
    "linux-aarch64": "bedit-linux-aarch64.tar.gz",
    "macos-arm64": "bedit-macos-arm64.tar.gz",
    "macos-x86_64": "bedit-macos-x86_64.tar.gz",
}
BINARIES = ("bedit", "bed", "bvi", "bnvim", "bnano", "bpico", "bemacs")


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


def write_checksums(output: Path) -> None:
    archives = sorted(output.glob("bedit-*.tar.gz"), key=lambda path: path.name)
    content = "".join(
        f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.name}\n" for path in archives
    )
    (output / "SHA256SUMS").write_text(content, encoding="utf-8")


def main() -> int:
    args = parse_args()
    root = Path(__file__).resolve().parent.parent
    binaries = [args.binary_dir / f"{name}-rust" for name in BINARIES]
    missing = [str(path) for path in binaries if not path.is_file() or not os.access(path, os.X_OK)]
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
        for binary in binaries:
            shutil.copy2(binary, payload / binary.name)
            (payload / binary.name).chmod(0o755)
        for source in required:
            shutil.copy2(source, stage / source.name)
        (stage / "install_bedit.sh").chmod(0o755)
        shutil.copytree(root / "man", stage / "man")
        with archive_path.open("wb") as raw:
            with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as compressed:
                with tarfile.open(fileobj=compressed, mode="w", format=tarfile.PAX_FORMAT) as archive:
                    add_tree(archive, stage, top)
    write_checksums(args.output)
    print(archive_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
