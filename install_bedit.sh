#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DESTDIR=${DESTDIR-}
SCOPE=
PREFIX=
MODE=
SUDO_HISTORY=
FROM_BUILD=
NON_INTERACTIVE=0
UNINSTALL=0
PURGE_CONFIG=0
PATH_UPDATE=ask
COPY=1
NAMES='bedit bed bvi bnvim bnano bpico bemacs'
LEGACY_EDITORS='vi nvim nano pico emacs ed'

usage() {
  cat <<'EOF'
Usage: ./install_bedit.sh [OPTIONS]

  --scope user|system       Install for this user or all users
  --prefix PATH             Override ~/.local or /usr/local
  --mode named|transparent  Named commands only, or named plus editor shims
  --sudo-history root_and_user|root_only
                            Machine sudo-history policy (default: root_and_user)
  --from-build PATH         Directory containing all seven *-rust binaries
  --non-interactive         Use deterministic defaults and never prompt
  --path-update yes|no      Explicitly allow/decline shell PATH modification
  --uninstall               Remove only files installed by Bedit
  --purge-config            With --uninstall, also remove machine config
  --help                    Show this help

Defaults: user scope uses named mode; system scope uses transparent mode;
sudo history is mirrored to root and user.
EOF
}

die() { echo "bedit: $*" >&2; exit 2; }
need_value() { [ "$#" -ge 2 ] || die "$1 requires a value"; }

# Validate every existing component without following links. Installation roots
# are administrator-controlled; any unexpected link or non-directory fails
# closed before mkdir/install/mv can redirect a privileged write.
validate_directory_topology() {
  topology_path=$1
  case $topology_path in /*) ;; *) die "internal non-absolute install path: $topology_path" ;; esac
  topology_cursor=
  old_ifs=$IFS; IFS=/
  set -f
  set -- $topology_path
  set +f
  IFS=$old_ifs
  for topology_part in "$@"; do
    [ -n "$topology_part" ] || continue
    topology_cursor="$topology_cursor/$topology_part"
    [ ! -L "$topology_cursor" ] || die "unsafe symlink in install path: $topology_cursor"
    if [ -e "$topology_cursor" ]; then
      [ -d "$topology_cursor" ] || die "non-directory install path component: $topology_cursor"
    fi
  done
}

validate_destination() {
  destination=$1
  [ ! -L "$destination" ] || is_bedit_link "$destination" || die "unsafe destination symlink: $destination"
  if [ -e "$destination" ] && [ ! -f "$destination" ]; then
    die "unsafe non-regular install destination: $destination"
  fi
}

while [ "$#" -gt 0 ]; do
  case $1 in
    --scope) need_value "$@"; SCOPE=$2; shift 2 ;;
    --prefix) need_value "$@"; PREFIX=$2; shift 2 ;;
    --mode) need_value "$@"; MODE=$2; shift 2 ;;
    --sudo-history) need_value "$@"; SUDO_HISTORY=$2; shift 2 ;;
    --from-build) need_value "$@"; FROM_BUILD=$2; shift 2 ;;
    --non-interactive) NON_INTERACTIVE=1; shift ;;
    --path-update) need_value "$@"; PATH_UPDATE=$2; shift 2 ;;
    --uninstall) UNINSTALL=1; shift ;;
    --purge-config) PURGE_CONFIG=1; shift ;;
    --no-copy) COPY=0; shift ;; # retained for isolated legacy maintenance tests
    --help|-h) usage; exit 0 ;;
    *) die "unknown installer option: $1" ;;
  esac
done

case ${SCOPE:-user} in user|system) ;; *) die '--scope must be user or system' ;; esac
case ${MODE:-named} in named|transparent) ;; *) die '--mode must be named or transparent' ;; esac
case ${SUDO_HISTORY:-root_and_user} in
  root_and_user|root_only) ;;
  root) SUDO_HISTORY=root_only ;;
  user) SUDO_HISTORY=root_and_user ;;
  *) die '--sudo-history must be root_and_user or root_only' ;;
esac
case $PATH_UPDATE in ask|yes|no) ;; *) die '--path-update must be yes or no' ;; esac
[ "$PURGE_CONFIG" -eq 0 ] || [ "$UNINSTALL" -eq 1 ] || die '--purge-config requires --uninstall'

if [ "$NON_INTERACTIVE" -eq 0 ] && [ -t 0 ]; then
  if [ -z "$SCOPE" ]; then
    printf '%s\n' 'Install Bedit for:' '  1. This user' '  2. All users'
    printf 'Selection [1]: '
    IFS= read -r answer || answer=
    case $answer in ''|1) SCOPE=user ;; 2) SCOPE=system ;; *) die 'selection must be 1 or 2' ;; esac
  fi
  if [ -z "$MODE" ]; then
    if [ "$SCOPE" = system ]; then
      default_mode=transparent; default_choice=1
      transparent_label='  1. Transparent protection of normal editor commands (default)'
      named_label='  2. Named Bedit commands only'
    else
      default_mode=named; default_choice=2
      transparent_label='  1. Transparent protection of normal editor commands'
      named_label='  2. Named Bedit commands only (default)'
    fi
    printf '%s\n' 'How should Bedit integrate with editors?' "$transparent_label" "$named_label"
    printf 'Selection [%s]: ' "$default_choice"
    IFS= read -r answer || answer=
    case $answer in '') MODE=$default_mode ;; 1) MODE=transparent ;; 2) MODE=named ;; *) die 'selection must be 1 or 2' ;; esac
  fi
  if [ -z "$SUDO_HISTORY" ]; then
    printf '%s\n' 'Where should Bedit store history for files edited via sudo?' \
      "  1. Root's and the invoking user's Bedit repositories (default)" \
      "  2. Root's Bedit repository only"
    printf 'Selection [1]: '
    IFS= read -r answer || answer=
    case $answer in ''|1) SUDO_HISTORY=root_and_user ;; 2) SUDO_HISTORY=root_only ;; *) die 'selection must be 1 or 2' ;; esac
  fi
fi

SCOPE=${SCOPE:-user}
if [ -z "$MODE" ]; then if [ "$SCOPE" = system ]; then MODE=transparent; else MODE=named; fi; fi
if [ -z "$PREFIX" ]; then
  if [ "$SCOPE" = user ]; then
    PREFIX=${HOME:?HOME is required}/.local
  else
    PREFIX=/usr/local
  fi
fi

case $PREFIX in
  /*) ;;
  *) die '--prefix must be an absolute path' ;;
esac
case $PREFIX in /|/usr|/usr/bin) die "refusing dangerous prefix: $PREFIX" ;; esac
case $PREFIX in *"
"*|*"'"*|*'"'*|*'\'*|*'`'*|*'$'*) die 'prefix contains unsafe shell characters' ;; esac
if [ -n "$DESTDIR" ]; then case $DESTDIR in /*) ;; *) die 'DESTDIR must be absolute' ;; esac; fi
if [ "$SCOPE" = system ] && [ -z "$DESTDIR" ] && [ "$(id -u)" -ne 0 ]; then
  die 'system installation must run as root (for example, with sudo)'
fi

BIN="$DESTDIR$PREFIX/bin"
LIBEXEC="$DESTDIR$PREFIX/libexec/bedit"
MAN="$DESTDIR$PREFIX/share/man/man1"
CONFIG_DIR=${BEDIT_CONFIG_DIR:-"$DESTDIR/etc/bedit"}
CONFIG="$CONFIG_DIR/config.toml"

if [ -z "$SUDO_HISTORY" ] && [ -f "$CONFIG" ]; then
  existing_policy=$(awk -F= '/^[[:space:]]*sudo_history[[:space:]]*=/ { gsub(/[[:space:]"]/, "", $2); print $2; exit }' "$CONFIG")
  case $existing_policy in
    root|root_only) SUDO_HISTORY=root_only ;;
    user|root_and_user) SUDO_HISTORY=root_and_user ;;
  esac
fi
SUDO_HISTORY=${SUDO_HISTORY:-root_and_user}

is_bedit_shim() {
  file=$1
  [ -f "$file" ] && { head -n 2 "$file" 2>/dev/null | grep -F 'Bedit transparent editor shim' >/dev/null; }
}

is_bedit_link() {
  file=$1
  [ -L "$file" ] || return 1
  case $(readlink "$file") in *libexec/bedit*) return 0 ;; *) return 1 ;; esac
}

restore_or_remove() {
  file=$1
  if is_bedit_link "$file" || is_bedit_shim "$file"; then rm -f "$file"; fi
  if [ ! -e "$file" ] && [ -e "$file.bedit-backup" ]; then mv "$file.bedit-backup" "$file"; fi
}

remove_manpage() {
  file=$1
  if [ -f "$file" ]; then rm -f "$file"; fi
  if [ ! -e "$file" ] && [ -e "$file.bedit-backup" ]; then mv "$file.bedit-backup" "$file"; fi
}

if [ "$UNINSTALL" -eq 1 ]; then
  installed=0
  if [ -f "$LIBEXEC/install-manifest" ] && grep -F 'mode=' "$LIBEXEC/install-manifest" >/dev/null 2>&1; then installed=1; fi
  for name in $NAMES; do
    restore_or_remove "$BIN/$name"
    if [ "$installed" -eq 1 ]; then remove_manpage "$MAN/$name.1"; fi
  done
  editors=$LEGACY_EDITORS
  if [ -f "$LIBEXEC/install-manifest" ]; then
    recorded=$(awk -F= '/^editors=/ { print $2; exit }' "$LIBEXEC/install-manifest")
    [ -z "$recorded" ] || editors=$recorded
  fi
  for editor in $editors; do restore_or_remove "$BIN/$editor"; done
  if [ "$installed" -eq 1 ]; then rm -rf "$LIBEXEC"; fi
  if [ "$PURGE_CONFIG" -eq 1 ]; then rm -f "$CONFIG"; fi
  echo "Bedit removed from $PREFIX; history was preserved."
  exit 0
fi

if [ "$COPY" -eq 1 ]; then
  if [ -n "${BEDIT_RUST_BIN_DIR-}" ]; then
    SOURCE=$BEDIT_RUST_BIN_DIR
  elif [ -n "$FROM_BUILD" ]; then
    SOURCE=$FROM_BUILD
  elif [ -d "$ROOT/payload" ]; then
    SOURCE=$ROOT/payload
  else
    SOURCE=$ROOT/target/release
  fi
  # Validate the full payload before creating or rerouting any install path.
  for name in $NAMES; do
    [ -x "$SOURCE/$name-rust" ] || { echo "bedit: incomplete payload: missing executable $SOURCE/$name-rust" >&2; exit 1; }
  done
fi

if [ "$COPY" -eq 0 ]; then SOURCE="$LIBEXEC/current"; fi
EDITOR_ROWS=$("$SOURCE/bedit-rust" --editor-registry)
[ -n "$EDITOR_ROWS" ] || die 'payload did not provide an editor registry'
EDITORS=$(printf '%s\n' "$EDITOR_ROWS" | awk '{print $1}' | tr '\n' ' ')

validate_directory_topology "$DESTDIR$PREFIX"
validate_directory_topology "$BIN"
validate_directory_topology "$DESTDIR$PREFIX/libexec"
validate_directory_topology "$LIBEXEC"
validate_directory_topology "$DESTDIR$PREFIX/share"
validate_directory_topology "$DESTDIR$PREFIX/share/man"
validate_directory_topology "$MAN"
validate_directory_topology "$CONFIG_DIR"
mkdir -p "$BIN" "$LIBEXEC" "$MAN"
chmod 755 "$BIN" "$LIBEXEC" "$MAN"

# Preserve a pre-production direct payload before moving it behind `current`.
for name in $NAMES; do
  legacy="$LIBEXEC/$name-rust"
  if [ -f "$legacy" ]; then
    if [ ! -f "$legacy.previous" ]; then cp -p "$legacy" "$legacy.previous"; fi
    rm -f "$legacy"
  fi
done
# Remove migration-era duplicate implementation payloads if an old install left them.
for name in bedit bed bvi bnano bpico bemacs; do rm -f "$BIN/$name-perl" "$LIBEXEC/$name-perl"; done

if [ "$COPY" -eq 1 ]; then
  release=$("$SOURCE/bedit-rust" --version 2>/dev/null | tr -cd 'A-Za-z0-9._-')
  [ -n "$release" ] || release=bedit-unknown
  instance="$release-$$"
  stage="$LIBEXEC/.stage-$$"
  trap 'rm -rf "$stage"' EXIT HUP INT TERM
  mkdir -p "$stage"
  chmod 755 "$stage"
  for name in $NAMES; do install -m 755 "$SOURCE/$name-rust" "$stage/$name-rust"; done
  mkdir -p "$LIBEXEC/versions"
  chmod 755 "$LIBEXEC/versions"
  mv "$stage" "$LIBEXEC/versions/$instance"
  ln -sfn "versions/$instance" "$LIBEXEC/current"
  printf 'mode=%s\nversion=%s\neditors=%s\n' "$MODE" "$release" "$EDITORS" >"$LIBEXEC/install-manifest"
  chmod 644 "$LIBEXEC/install-manifest"
  trap - EXIT HUP INT TERM
else
  [ -x "$LIBEXEC/current/bedit-rust" ] || { echo 'bedit: no installed payload for --no-copy' >&2; exit 1; }
fi

backup_external() {
  file=$1
  validate_destination "$file"
  if [ -e "$file" ] || [ -L "$file" ]; then
    if ! is_bedit_link "$file" && ! is_bedit_shim "$file" && [ ! -e "$file.bedit-backup" ]; then
      mv "$file" "$file.bedit-backup"
    else
      rm -f "$file"
    fi
  fi
}

install_named_link() {
  name=$1; file="$BIN/$name"
  backup_external "$file"
  ln -s "../libexec/bedit/current/$name-rust" "$file.new-$$"
  mv -f "$file.new-$$" "$file"
}

for name in $NAMES; do install_named_link "$name"; done

# Install manual pages when present in either a source checkout or release archive.
if [ -d "$ROOT/man/man1" ]; then
  for name in $NAMES; do
    source_man="$ROOT/man/man1/$name.1"; target_man="$MAN/$name.1"
    [ -f "$source_man" ] || continue
    validate_destination "$target_man"
    if [ -e "$target_man" ] && ! grep -F 'Bedit' "$target_man" >/dev/null 2>&1 && [ ! -e "$target_man.bedit-backup" ]; then
      mv "$target_man" "$target_man.bedit-backup"
    fi
    install -m 644 "$source_man" "$target_man.new-$$"
    mv -f "$target_man.new-$$" "$target_man"
  done
fi

install_transparent() {
  editor=$1; wrapper=$2; file="$BIN/$editor"
  backup_external "$file"
  cat >"$file.new-$$" <<EOF
#!/bin/sh
# Bedit transparent editor shim
set -eu
BEDIT_EDITOR_ALIAS='$editor'
BEDIT_SHIM_DIR='$BIN'
export BEDIT_EDITOR_ALIAS BEDIT_SHIM_DIR
exec '$LIBEXEC/current/$wrapper-rust' "\$@"
EOF
  chmod 755 "$file.new-$$"
  mv -f "$file.new-$$" "$file"
}

printf '%s\n' "$EDITOR_ROWS" | while read -r editor wrapper; do
  if [ "$MODE" = transparent ]; then install_transparent "$editor" "$wrapper"; else restore_or_remove "$BIN/$editor"; fi
done

write_config() {
  validate_directory_topology "$CONFIG_DIR"
  validate_destination "$CONFIG"
  if [ ! -d "$CONFIG_DIR" ]; then mkdir -p "$CONFIG_DIR"; chmod 755 "$CONFIG_DIR"; fi
  temp="$CONFIG_DIR/.config.toml.$$"
  trap 'rm -f "$temp"' EXIT HUP INT TERM
  if [ -f "$CONFIG" ]; then
    awk -v policy="$SUDO_HISTORY" '
      BEGIN { written = 0 }
      /^[[:space:]]*sudo_history[[:space:]]*=/ {
        if (!written) { print "sudo_history = \"" policy "\""; written = 1 }
        next
      }
      { print }
      END { if (!written) print "sudo_history = \"" policy "\"" }
    ' "$CONFIG" >"$temp"
  else
    printf 'sudo_history = "%s"\n' "$SUDO_HISTORY" >"$temp"
  fi
  chmod 644 "$temp"
  if [ ! -f "$CONFIG" ] || ! cmp -s "$temp" "$CONFIG"; then
    if [ -f "$CONFIG" ]; then cp -p "$CONFIG" "$CONFIG.previous"; fi
    mv "$temp" "$CONFIG"
  else
    rm -f "$temp"
  fi
  chmod 644 "$CONFIG"
  trap - EXIT HUP INT TERM
}

if [ "$SCOPE" = system ] || [ -n "${BEDIT_CONFIG_DIR-}" ]; then
  write_config
else
  echo 'User install does not change machine sudo policy; root-and-user mirroring remains the runtime default unless an administrator sets /etc/bedit/config.toml.'
fi

if [ "$SCOPE" = user ]; then
  case :${PATH-}: in
    *:"$PREFIX/bin":*) ;;
    *)
      echo "$PREFIX/bin is not on PATH. Add: export PATH=\"$PREFIX/bin:\$PATH\""
      decision=$PATH_UPDATE
      if [ "$decision" = ask ] && [ "$NON_INTERACTIVE" -eq 0 ] && [ -t 0 ]; then
        printf 'Update your shell startup file? [y/N]: '
        IFS= read -r answer || answer=
        case $answer in y|Y|yes|YES) decision=yes ;; *) decision=no ;; esac
      fi
      if [ "$decision" = yes ]; then
        case ${SHELL-} in */zsh) startup=${HOME:?}/.zshrc ;; */bash) startup=${HOME:?}/.bashrc ;; *) startup= ;; esac
        if [ -z "$startup" ]; then
          echo 'Shell startup file is uncertain; PATH was not modified.'
        else
          line="export PATH=\"$PREFIX/bin:\$PATH\""
          if [ ! -f "$startup" ] || ! grep -Fx "$line" "$startup" >/dev/null 2>&1; then
            if [ -f "$startup" ]; then cp -p "$startup" "$startup.bedit-backup"; fi
            printf '\n%s\n' "$line" >>"$startup"
          fi
        fi
      fi
      ;;
  esac
fi

echo "Bedit installed for $SCOPE use in $PREFIX ($MODE mode)."
