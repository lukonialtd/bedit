#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PREFIX=${HOME:?}/.local
IMPLEMENTATION=rust
COPY=1

while [ "$#" -gt 0 ]; do
  case $1 in
    --prefix) [ "$#" -ge 2 ] || { echo 'bedit: --prefix requires a path' >&2; exit 2; }; PREFIX=$2; shift 2 ;;
    --implementation) [ "$#" -ge 2 ] || { echo 'bedit: --implementation requires rust or perl' >&2; exit 2; }; IMPLEMENTATION=$2; shift 2 ;;
    --no-copy) COPY=0; shift ;;
    *) echo "bedit: unknown installer option: $1" >&2; exit 2 ;;
  esac
done

case $IMPLEMENTATION in rust|perl) ;; *) echo 'bedit: implementation must be rust or perl' >&2; exit 2 ;; esac
BIN="$PREFIX/bin"
LIBEXEC="$PREFIX/libexec/bedit"
mkdir -p "$BIN" "$LIBEXEC"

if [ "$COPY" -eq 1 ]; then
  RUST_DIR=${BEDIT_RUST_BIN_DIR:-"$ROOT/target/release"}
  if [ -z "${BEDIT_RUST_BIN_DIR-}" ]; then
    cargo build --manifest-path "$ROOT/Cargo.toml" --release --bins
  fi
  for name in bedit bed bvi bnano bpico bemacs; do
    install -m 755 "$RUST_DIR/$name-rust" "$LIBEXEC/$name-rust"
    install -m 755 "$ROOT/bin/$name-perl" "$LIBEXEC/$name-perl"
    ln -sfn "../libexec/bedit/$name-perl" "$BIN/$name-perl"
  done
fi

for name in bedit bed bvi bnano bpico bemacs; do
  [ -x "$LIBEXEC/$name-$IMPLEMENTATION" ] || { echo "bedit: missing installed $name-$IMPLEMENTATION" >&2; exit 1; }
done
for name in bedit bed bvi bnano bpico bemacs; do
  ln -sfn "../libexec/bedit/$name-$IMPLEMENTATION" "$BIN/$name"
done
