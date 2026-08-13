#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PREFIX=${HOME:?}/.local
COPY=1
SUDO_HISTORY=
DESTDIR=${DESTDIR-}

while [ "$#" -gt 0 ]; do
  case $1 in
    --prefix) [ "$#" -ge 2 ] || { echo 'bedit: --prefix requires a path' >&2; exit 2; }; PREFIX=$2; shift 2 ;;
    --no-copy) COPY=0; shift ;;
    --sudo-history) [ "$#" -ge 2 ] || { echo 'bedit: --sudo-history requires root or user' >&2; exit 2; }; SUDO_HISTORY=$2; shift 2 ;;
    *) echo "bedit: unknown installer option: $1" >&2; exit 2 ;;
  esac
done

case ${SUDO_HISTORY:-root} in
  root|user) ;;
  *) echo 'bedit: --sudo-history must be root or user' >&2; exit 2 ;;
esac
if [ -z "$SUDO_HISTORY" ]; then
  SUDO_HISTORY=root
  if [ -t 0 ]; then
    printf '%s\n' 'Where should Bedit store history for files edited via sudo?' \
      '  1. Root'"'"'s Bedit repository (default; central admin audit)' \
      '  2. The invoking user'"'"'s Bedit repository'
    printf 'Selection [1]: '
    IFS= read -r answer || answer=
    case $answer in ''|1) SUDO_HISTORY=root ;; 2) SUDO_HISTORY=user ;; *) echo 'bedit: selection must be 1 or 2' >&2; exit 2 ;; esac
  fi
fi

BIN="$DESTDIR$PREFIX/bin"
LIBEXEC="$DESTDIR$PREFIX/libexec/bedit"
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

CONFIG_DIR=${BEDIT_CONFIG_DIR:-"$DESTDIR/etc/bedit"}
CONFIG="$CONFIG_DIR/config.toml"
mkdir -p "$CONFIG_DIR"
TEMP="$CONFIG_DIR/.config.toml.$$"
trap 'rm -f "$TEMP"' EXIT HUP INT TERM
if [ -f "$CONFIG" ]; then
  awk -v policy="$SUDO_HISTORY" '
    BEGIN { written = 0 }
    /^[[:space:]]*sudo_history[[:space:]]*=/ {
      if (!written) { print "sudo_history = \"" policy "\""; written = 1 }
      next
    }
    { print }
    END { if (!written) print "sudo_history = \"" policy "\"" }
  ' "$CONFIG" >"$TEMP"
else
  printf 'sudo_history = "%s"\n' "$SUDO_HISTORY" >"$TEMP"
fi
chmod 644 "$TEMP"
if [ ! -f "$CONFIG" ] || ! cmp -s "$TEMP" "$CONFIG"; then
  if [ -f "$CONFIG" ]; then cp -p "$CONFIG" "$CONFIG.previous"; fi
  mv "$TEMP" "$CONFIG"
else
  rm -f "$TEMP"
fi
trap - EXIT HUP INT TERM
for name in $NAMES; do
  ln -sfn "../libexec/bedit/$name-rust" "$BIN/$name"
done

# Remove stale migration-era routes during an update; Git retains their history.
for name in bedit bed bvi bnano bpico bemacs; do
  rm -f "$BIN/$name-perl" "$LIBEXEC/$name-perl"
done
