#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-production-install.XXXXXX")
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
fail() { echo "[production-install][FAIL] $*" >&2; exit 1; }
NAMES='bedit bed bvi bnvim bnano bpico bemacs bedit-ide'

make_payload() {
  dir=$1; mkdir -p "$dir"
  for name in $NAMES; do
    payload_name=$name-rust; [ "$name" != bedit-ide ] || payload_name=bedit-ide
    cat >"$dir/$payload_name" <<EOF
#!/bin/sh
case \${1-} in --trusted-install-helper) exec '$ROOT/target/release/bedit-rust' "\$@";; esac
case \${1-} in --version|-V) echo 'bedit 0.1.1'; exit 0;; esac
case \${1-} in --editor-registry) printf '%s\n' 'vi bvi' 'vim bvi' 'view bvi' 'ex bvi' 'rvim bvi' 'rview bvi' 'nvim bnvim' 'nano bnano' 'rnano bnano' 'pico bpico' 'emacs bemacs' 'emacs-nox bemacs' 'xemacs bemacs' 'ed bed' 'micro bvi' 'joe bvi' 'jstar bvi' 'jed bvi' 'mcedit bvi'; exit 0;; esac
if [ -n "\${BEDIT_EDITOR_ALIAS-}" ]; then
  old_ifs=\$IFS; IFS=:
  for directory in \${PATH-}; do
    [ "\$directory" = "\${BEDIT_SHIM_DIR-}" ] && continue
    if [ -x "\$directory/\$BEDIT_EDITOR_ALIAS" ]; then IFS=\$old_ifs; exec "\$directory/\$BEDIT_EDITOR_ALIAS" "\$@"; fi
  done
  IFS=\$old_ifs; echo "bedit: \$BEDIT_EDITOR_ALIAS is not installed" >&2; exit 255
fi
case '$name' in
  bvi) exec "\${BEDIT_EDITOR:?}" "\$@" ;;
  bnvim) exec "\${BEDIT_EDITOR:?}" "\$@" ;;
  bnano) exec "\${BEDIT_EDITOR:?}" "\$@" ;;
  bpico) exec "\${BEDIT_EDITOR:?}" "\$@" ;;
  bemacs) exec "\${BEDIT_EDITOR:?}" "\$@" ;;
  bed) exec "\${BEDIT_EDITOR:?}" "\$@" ;;
  *) echo 'fake bedit';;
esac
EOF
    chmod 755 "$dir/$payload_name"
  done
}

PAYLOAD="$TMP/payload"
make_payload "$PAYLOAD"

# The complete interactive question flow is bounded and uses an isolated HOME.
if command -v script >/dev/null 2>&1; then
  mkdir -p "$TMP/interactive-home" "$TMP/interactive-real"
  printf '#!/bin/sh\necho interactive-real-vi\n' >"$TMP/interactive-real/vi"; chmod 755 "$TMP/interactive-real/vi"
  printf '1\n1\n1\nn\n' | timeout 8 script -qec \
    "HOME='$TMP/interactive-home' PATH='$TMP/interactive-real:/usr/bin:/bin' BEDIT_RUST_BIN_DIR='$PAYLOAD' '$ROOT/install_bedit.sh'" \
    "$TMP/interactive.typescript" >/dev/null
  grep -F 'Install Bedit for:' "$TMP/interactive.typescript" >/dev/null || fail 'interactive scope prompt'
  grep -F 'How should Bedit integrate' "$TMP/interactive.typescript" >/dev/null || fail 'interactive mode prompt'
  grep -F 'Where should Bedit store history' "$TMP/interactive.typescript" >/dev/null || fail 'interactive sudo prompt'
  [ -x "$TMP/interactive-home/.local/bin/vi" ] || fail 'interactive transparent selection'
fi

# CLI validation and stable version behavior.
"$ROOT/install_bedit.sh" --help | grep -F -- '--scope user|system' >/dev/null || fail 'installer help'
if "$ROOT/install_bedit.sh" --non-interactive --scope invalid --from-build "$PAYLOAD" >/dev/null 2>&1; then fail 'invalid scope accepted'; fi
if "$ROOT/install_bedit.sh" --non-interactive --mode invalid --from-build "$PAYLOAD" >/dev/null 2>&1; then fail 'invalid mode accepted'; fi
if "$ROOT/install_bedit.sh" --non-interactive --prefix relative --from-build "$PAYLOAD" >/dev/null 2>&1; then fail 'relative prefix accepted'; fi
if "$ROOT/install_bedit.sh" --non-interactive --prefix /usr/bin --from-build "$PAYLOAD" >/dev/null 2>&1; then fail '/usr/bin prefix accepted'; fi
"$ROOT/target/debug/bedit-rust" --version | grep -Fx 'bedit 0.1.1' >/dev/null || fail 'stable version output'

# User/named defaults install the complete named command set without config/root.
HOME="$TMP/user-home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope user --from-build "$PAYLOAD" >"$TMP/user.out"
for name in $NAMES; do
  [ -L "$TMP/user-home/.local/bin/$name" ] || fail "user named command $name"
done
for editor in vi nvim nano pico emacs ed; do
  [ ! -e "$TMP/user-home/.local/bin/$editor" ] || fail "named mode installed $editor"
done
[ ! -e "$TMP/user-home/.local/etc/bedit/config.toml" ] || fail 'user install wrote machine config'
grep -F 'administrator sets /etc/bedit/config.toml' "$TMP/user.out" >/dev/null || fail 'user sudo-policy explanation'
! grep -F 'Selection [' "$TMP/user.out" >/dev/null || fail 'non-interactive installer prompted'
HOME="$TMP/user-home" PATH="$TMP/user-home/.local/bin:/usr/bin:/bin" \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --from-build "$PAYLOAD" >"$TMP/path-present.out"
! grep -F 'is not on PATH' "$TMP/path-present.out" >/dev/null || fail 'PATH-present false warning'

# System installs default to transparent mode and dual sudo history.
DESTDIR="$TMP/system-root" HOME="$TMP/system-home" PATH=/usr/bin:/bin \
  "$ROOT/install_bedit.sh" --non-interactive --scope system --from-build "$PAYLOAD" >/dev/null
for name in $NAMES; do
  [ -L "$TMP/system-root/usr/local/bin/$name" ] || fail "system named command $name"
done
for editor in vi vim nvim nano pico emacs ed micro joe jstar jed mcedit; do
  [ -x "$TMP/system-root/usr/local/bin/$editor" ] || fail "system default transparent shim $editor"
done
grep -Fx 'sudo_history = "root_and_user"' "$TMP/system-root/etc/bedit/config.toml" >/dev/null || fail 'system dual policy default'
[ "$(stat -c %a "$TMP/system-root/usr/local/libexec/bedit")" = 755 ] || fail 'system support permissions'
[ ! -e "$TMP/system-root/usr/bin/bedit" ] || fail 'installer touched /usr/bin'

# System transparent mode remains inside its isolated prefix and keeps named commands.
mkdir -p "$TMP/system-real"; cp "$TMP/real-bin/vi" "$TMP/system-real/vi" 2>/dev/null || true
if [ ! -x "$TMP/system-real/vi" ]; then printf '#!/bin/sh\necho system-real-vi\n' >"$TMP/system-real/vi"; chmod 755 "$TMP/system-real/vi"; fi
DESTDIR="$TMP/system-transparent" HOME="$TMP/system-home" PATH="$TMP/system-real:/usr/bin:/bin" \
  "$ROOT/install_bedit.sh" --non-interactive --scope system --mode transparent --from-build "$PAYLOAD" >/dev/null
[ -L "$TMP/system-transparent/usr/local/bin/bvi" ] || fail 'system transparent named command'
[ -x "$TMP/system-transparent/usr/local/bin/vi" ] || fail 'system transparent vi shim'
[ ! -e "$TMP/system-transparent/usr/bin/vi" ] || fail 'system transparent touched /usr/bin'

# Transparent mode keeps named commands and reaches the real editor later on PATH.
mkdir -p "$TMP/real-bin" "$TMP/transparent-home"
cat >"$TMP/real-bin/vi" <<'EOF'
#!/bin/sh
printf 'REAL_VI:%s\n' "$*"
EOF
chmod 755 "$TMP/real-bin/vi"
HOME="$TMP/transparent-home" PATH="$TMP/real-bin:/usr/bin:/bin" \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --mode transparent \
  --from-build "$PAYLOAD" >/dev/null
[ -L "$TMP/transparent-home/.local/bin/bvi" ] || fail 'transparent mode lost named bvi'
[ -x "$TMP/transparent-home/.local/bin/vi" ] || fail 'transparent vi shim missing'
PATH="$TMP/transparent-home/.local/bin:$TMP/real-bin:/usr/bin:/bin" \
  "$TMP/transparent-home/.local/bin/vi" marker >"$TMP/transparent-vi.out"
grep -Fx 'REAL_VI:marker' "$TMP/transparent-vi.out" >/dev/null || fail 'transparent vi recursed'

# Mode changes are idempotent and remove only obsolete Bedit-owned shims.
HOME="$TMP/transparent-home" PATH="$TMP/real-bin:/usr/bin:/bin" \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --mode named --from-build "$PAYLOAD" >/dev/null
[ ! -e "$TMP/transparent-home/.local/bin/vi" ] || fail 'transparent shim survived named upgrade'
HOME="$TMP/transparent-home" PATH="$TMP/real-bin:/usr/bin:/bin" \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --mode transparent --from-build "$PAYLOAD" >/dev/null

# Uninstall removes Bedit files, preserves history/config, and reveals real vi.
mkdir -p "$TMP/transparent-home/.bedit-history"
printf keep >"$TMP/transparent-home/.bedit-history/data"
HOME="$TMP/transparent-home" PATH="$TMP/real-bin:/usr/bin:/bin" \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --uninstall >/dev/null
HOME="$TMP/transparent-home" PATH="$TMP/real-bin:/usr/bin:/bin" \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --uninstall >/dev/null
[ ! -e "$TMP/transparent-home/.local/bin/bedit" ] || fail 'uninstall left named command'
[ ! -e "$TMP/transparent-home/.local/libexec/bedit/current" ] || fail 'uninstall left active support'
[ ! -e "$TMP/transparent-home/.local/share/man/man1/bedit.1" ] || fail 'uninstall left Bedit manual'
[ -f "$TMP/transparent-home/.bedit-history/data" ] || fail 'uninstall removed history'
PATH="$TMP/transparent-home/.local/bin:$TMP/real-bin:/usr/bin:/bin" vi marker | grep -Fx 'REAL_VI:marker' >/dev/null || fail 'uninstall did not reveal vi'

# Existing command files are backed up and restored, never discarded.
mkdir -p "$TMP/restore-prefix/bin" "$TMP/restore-home"
printf '#!/bin/sh\necho ORIGINAL_PREFIX_VI\n' >"$TMP/restore-prefix/bin/vi"; chmod 755 "$TMP/restore-prefix/bin/vi"
HOME="$TMP/restore-home" PATH="$TMP/restore-prefix/bin:$TMP/real-bin:/usr/bin:/bin" \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --prefix "$TMP/restore-prefix" \
  --mode transparent --from-build "$PAYLOAD" >/dev/null
[ -f "$TMP/restore-prefix/bin/vi.bedit-backup" ] || fail 'existing editor backup missing'
HOME="$TMP/restore-home" PATH="$TMP/real-bin:/usr/bin:/bin" \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --prefix "$TMP/restore-prefix" --uninstall >/dev/null
"$TMP/restore-prefix/bin/vi" | grep -Fx ORIGINAL_PREFIX_VI >/dev/null || fail 'existing editor not restored'

# A custom prefix containing spaces is repeatable. Incomplete payload validation is fail-first.
SPACE="$TMP/prefix with spaces"
HOME="$TMP/custom-home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope user --prefix "$SPACE" --from-build "$PAYLOAD" >/dev/null
HOME="$TMP/custom-home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope user --prefix "$SPACE" --from-build "$PAYLOAD" >/dev/null
[ -x "$SPACE/libexec/bedit/current/bedit-rust" ] || fail 'space prefix install'
PAYLOAD2="$TMP/payload2"; make_payload "$PAYLOAD2"
sed 's/bedit 0\.1\.1/bedit 0.2.0/' "$PAYLOAD2/bedit-rust" >"$PAYLOAD2/bedit-rust.new"; mv "$PAYLOAD2/bedit-rust.new" "$PAYLOAD2/bedit-rust"; chmod 755 "$PAYLOAD2/bedit-rust"
old_current=$(readlink "$SPACE/libexec/bedit/current")
HOME="$TMP/custom-home" PATH=/usr/bin:/bin "$ROOT/install_bedit.sh" --non-interactive --scope user --prefix "$SPACE" --from-build "$PAYLOAD2" >/dev/null
"$SPACE/bin/bedit" --version | grep -Fx 'bedit 0.2.0' >/dev/null || fail 'upgrade did not publish new payload'
[ "$(readlink "$SPACE/libexec/bedit/current")" != "$old_current" ] || fail 'upgrade did not atomically reroute current payload'
mkdir "$TMP/incomplete"; cp "$PAYLOAD/bedit-rust" "$TMP/incomplete/"
if HOME="$TMP/fail-home" "$ROOT/install_bedit.sh" --non-interactive --scope user --prefix "$TMP/fail-prefix" --from-build "$TMP/incomplete" >/dev/null 2>&1; then fail 'incomplete payload accepted'; fi
[ ! -e "$TMP/fail-prefix" ] || fail 'incomplete payload changed install target'
current_before=$(readlink "$SPACE/libexec/bedit/current")
if HOME="$TMP/custom-home" "$ROOT/install_bedit.sh" --non-interactive --scope user --prefix "$SPACE" --from-build "$TMP/incomplete" >/dev/null 2>&1; then fail 'incomplete upgrade accepted'; fi
[ "$(readlink "$SPACE/libexec/bedit/current")" = "$current_before" ] || fail 'incomplete upgrade rerouted payload'

# PATH handling is explicit, backed up, and idempotent.
mkdir -p "$TMP/path-home"; printf '# existing\n' >"$TMP/path-home/.bashrc"; cp "$TMP/path-home/.bashrc" "$TMP/path-before"
HOME="$TMP/path-home" SHELL=/bin/bash PATH=/usr/bin:/bin \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --path-update yes --from-build "$PAYLOAD" >/dev/null
cmp "$TMP/path-before" "$TMP/path-home/.bashrc.bedit-backup" >/dev/null || fail 'PATH startup backup'
[ "$(grep -Fc 'export PATH=' "$TMP/path-home/.bashrc")" -eq 1 ] || fail 'PATH line count'
HOME="$TMP/path-home" SHELL=/bin/bash PATH=/usr/bin:/bin \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --path-update yes --from-build "$PAYLOAD" >/dev/null
[ "$(grep -Fc 'export PATH=' "$TMP/path-home/.bashrc")" -eq 1 ] || fail 'PATH line duplicated'
mkdir -p "$TMP/decline-home"; printf '# untouched\n' >"$TMP/decline-home/.bashrc"
HOME="$TMP/decline-home" SHELL=/bin/bash PATH=/usr/bin:/bin \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --path-update no --from-build "$PAYLOAD" >/dev/null
grep -Fx '# untouched' "$TMP/decline-home/.bashrc" >/dev/null || fail 'declined PATH modification changed startup'

# System config keeps unrelated values, is backed up, and survives uninstall by default.
mkdir -p "$TMP/config-root"; printf 'site_name = "lab"\nsudo_history = "root"\n' >"$TMP/config-root/config.toml"
cp "$TMP/config-root/config.toml" "$TMP/config-before"
DESTDIR="$TMP/config-system" BEDIT_CONFIG_DIR="$TMP/config-root" HOME="$TMP/config-home" PATH=/usr/bin:/bin \
  "$ROOT/install_bedit.sh" --non-interactive --scope system --sudo-history root_and_user --from-build "$PAYLOAD" >/dev/null
grep -Fx 'site_name = "lab"' "$TMP/config-root/config.toml" >/dev/null || fail 'config unrelated value lost'
grep -Fx 'sudo_history = "root_and_user"' "$TMP/config-root/config.toml" >/dev/null || fail 'config policy update'
cmp "$TMP/config-before" "$TMP/config-root/config.toml.previous" >/dev/null || fail 'config backup'
DESTDIR="$TMP/config-system" BEDIT_CONFIG_DIR="$TMP/config-root" HOME="$TMP/config-home" PATH=/usr/bin:/bin \
  "$ROOT/install_bedit.sh" --non-interactive --scope system --uninstall >/dev/null
[ -f "$TMP/config-root/config.toml" ] || fail 'uninstall removed config'
DESTDIR="$TMP/config-system" BEDIT_CONFIG_DIR="$TMP/config-root" HOME="$TMP/config-home" PATH=/usr/bin:/bin \
  "$ROOT/install_bedit.sh" --non-interactive --scope system --uninstall --purge-config >/dev/null
[ ! -e "$TMP/config-root/config.toml" ] || fail 'explicit config purge failed'

# Deterministic release archives contain a Cargo-free install payload and checksums.
DIST="$TMP/dist"; chmod 755 "$ROOT/scripts/package_release.py"
if "$ROOT/scripts/package_release.py" --target linux-x86_64 --binary-dir "$TMP/incomplete" --output "$TMP/incomplete-dist" >/dev/null 2>&1; then fail 'packager accepted incomplete payload'; fi
[ ! -e "$TMP/incomplete-dist/bedit-linux-x86_64.tar.gz" ] || fail 'incomplete packager published archive'
for target in linux-x86_64 linux-aarch64 macos-arm64 macos-x86_64; do
  "$ROOT/scripts/package_release.py" --target "$target" --binary-dir "$PAYLOAD" --output "$DIST" >/dev/null
done
for artifact in bedit-linux-x86_64.tar.gz bedit-linux-aarch64.tar.gz bedit-macos-arm64.tar.gz bedit-macos-x86_64.tar.gz; do
  [ -f "$DIST/$artifact" ] || fail "release artifact $artifact"
  grep -F "  $artifact" "$DIST/SHA256SUMS" >/dev/null || fail "checksum $artifact"
done
(cd "$DIST" && sha256sum -c SHA256SUMS >/dev/null) || fail 'release checksums invalid'
mkdir "$TMP/extracted"; tar -xzf "$DIST/bedit-linux-x86_64.tar.gz" -C "$TMP/extracted"
RELEASE_DIR="$TMP/extracted/bedit-linux-x86_64"
for path in install_bedit.sh README.txt INSTALL.md LICENSE payload/bedit-rust payload/bedit-ide man/man1/bedit.1; do
  [ -e "$RELEASE_DIR/$path" ] || fail "archive missing $path"
done
MANPAGE="$RELEASE_DIR/man/man1/bedit.1"
grep -F '.B -ls' "$MANPAGE" >/dev/null || fail 'bedit man page omits -ls'
grep -F 'FILE  REV  TYPE' "$MANPAGE" >/dev/null || fail 'bedit man page omits listing columns'
! grep -i 'rust' "$MANPAGE" >/dev/null || fail 'bedit man page exposes implementation language'
for option in '-r' '-g' '-s' '-w' '-d' '-h'; do
  grep -F -- ".B $option" "$MANPAGE" >/dev/null || fail "bedit man page omits $option"
done
mkdir "$TMP/no-cargo"; printf '#!/bin/sh\nexit 99\n' >"$TMP/no-cargo/cargo"; chmod 755 "$TMP/no-cargo/cargo"
HOME="$TMP/release-home" PATH="$TMP/no-cargo:/usr/bin:/bin" \
  "$RELEASE_DIR/install_bedit.sh" --non-interactive --scope user --prefix "$TMP/release-prefix" >/dev/null
"$TMP/release-prefix/bin/bedit" --version | grep -Fx 'bedit 0.1.1' >/dev/null || fail 'extracted release install'
first_hash=$(sha256sum "$DIST/bedit-linux-x86_64.tar.gz" | awk '{print $1}')
"$ROOT/scripts/package_release.py" --target linux-x86_64 --binary-dir "$PAYLOAD" --output "$DIST" >/dev/null
[ "$(sha256sum "$DIST/bedit-linux-x86_64.tar.gz" | awk '{print $1}')" = "$first_hash" ] || fail 'release archive is not deterministic'

# Transparent installation is independent of editor availability.
mkdir -p "$TMP/tool-bin" "$TMP/detect-home"
for tool in cat dirname tr mkdir chmod install mv ln head grep readlink rm awk cp cmp; do ln -s "$(command -v "$tool")" "$TMP/tool-bin/$tool"; done
printf '#!/bin/sh\necho detected-vi\n' >"$TMP/tool-bin/vi"; chmod 755 "$TMP/tool-bin/vi"
HOME="$TMP/detect-home" PATH="$TMP/tool-bin" \
  "$ROOT/install_bedit.sh" --non-interactive --scope user --mode transparent --from-build "$PAYLOAD" >"$TMP/detect.out"
[ -x "$TMP/detect-home/.local/bin/vi" ] || fail 'present editor shim missing'
[ -x "$TMP/detect-home/.local/bin/nvim" ] || fail 'absent editor shim missing'

echo '[production-install] installer contract complete'
