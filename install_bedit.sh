#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PREFIX=${HOME:?}/.local
COPY=1

while [ "$#" -gt 0 ]; do
  case $1 in
    --prefix) [ "$#" -ge 2 ] || { echo 'bedit: --prefix requires a path' >&2; exit 2; }; PREFIX=$2; shift 2 ;;
    --no-copy) COPY=0; shift ;;
    *) echo "bedit: unknown installer option: $1" >&2; exit 2 ;;
  esac
done

BIN="$PREFIX/bin"
LIBEXEC="$PREFIX/libexec/bedit"
mkdir -p "$BIN" "$LIBEXEC"
NAMES='bedit bed bvi bnvim bnano bpico bemacs'

if [ "$COPY" -eq 1 ]; then
  RUST_DIR=${BEDIT_RUST_BIN_DIR:-"$ROOT/target/release"}
  if [ -z "${BEDIT_RUST_BIN_DIR-}" ]; then
    cargo build --manifest-path "$ROOT/Cargo.toml" --release --bins
  fi
  for name in $NAMES; do
    [ -x "$RUST_DIR/$name-rust" ] || { echo "bedit: missing build $name-rust" >&2; exit 1; }
  done
  for name in $NAMES; do
    source="$RUST_DIR/$name-rust"
    target="$LIBEXEC/$name-rust"
    if [ -e "$target" ] && ! cmp -s "$source" "$target"; then
      cp -p "$target" "$target.previous"
    fi
    install -m 755 "$source" "$target.new"
    mv "$target.new" "$target"
  done
fi

for name in $NAMES; do
  [ -x "$LIBEXEC/$name-rust" ] || { echo "bedit: missing installed $name-rust" >&2; exit 1; }
done
for name in $NAMES; do
  ln -sfn "../libexec/bedit/$name-rust" "$BIN/$name"
done

# Remove stale migration-era routes during an update; Git retains their history.
for name in bedit bed bvi bnano bpico bemacs; do
  rm -f "$BIN/$name-perl" "$LIBEXEC/$name-perl"
done
