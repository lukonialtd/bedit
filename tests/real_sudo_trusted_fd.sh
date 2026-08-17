#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="$ROOT/target/debug/bed-rust"
BASE=$(mktemp -d /tmp/bedit-sudo-trusted.XXXXXX)
ROOT_STORE=/root/bedit
WORK="$BASE/work"
VICTIM="$BASE/victim"
CONFIG="$BASE/config.toml"
BED_REPO=/home/bedit/bedit
FAF_REPO=/home/faf/bedit
ROOT_SAVED=/root/.bedit-sudo-matrix-saved-$$
BED_SAVED=/home/bedit/.bedit-sudo-matrix-saved-$$
FAF_SAVED=/home/faf/.bedit-sudo-matrix-saved-$$
ROOT_MOVED=0
BED_MOVED=0
FAF_MOVED=0

fail() { echo "[real-sudo-trusted][FAIL] $*" >&2; exit 1; }

cleanup() {
  set +e
  for pair in "$ROOT_STORE:$BASE/cleanup-root:$ROOT_SAVED:$ROOT_MOVED" \
              "$BED_REPO:$BASE/cleanup-bedit:$BED_SAVED:$BED_MOVED" \
              "$FAF_REPO:$BASE/cleanup-faf:$FAF_SAVED:$FAF_MOVED"; do
    repo=${pair%%:*}; rest=${pair#*:}; quarantine=${rest%%:*}; rest=${rest#*:}
    saved=${rest%%:*}; moved=${rest##*:}
    if sudo -n test -e "$repo" || sudo -n test -L "$repo"; then
      sudo -n mv -- "$repo" "$quarantine" 2>/dev/null || true
    fi
    if [ "$moved" -eq 1 ] && sudo -n test -e "$saved"; then
      sudo -n mv -- "$saved" "$repo" 2>/dev/null || true
    fi
  done
  sudo -n find "$BASE" -type f -o -type l 2>/dev/null | xargs -r sudo -n rm -f --
  sudo -n find "$BASE" -depth -type d -empty -delete 2>/dev/null || true
}
trap cleanup EXIT HUP INT TERM

sudo -n true || fail 'non-interactive sudo ticket unavailable'
if [ -e "$ROOT_SAVED" ] || [ -e "$BED_SAVED" ] || [ -e "$FAF_SAVED" ]; then
  fail 'saved-repository path collision'
fi
if sudo -n test -e "$ROOT_STORE"; then sudo -n mv -- "$ROOT_STORE" "$ROOT_SAVED"; ROOT_MOVED=1; fi
if sudo -n test -e "$BED_REPO"; then sudo -n mv -- "$BED_REPO" "$BED_SAVED"; BED_MOVED=1; fi
if sudo -n test -e "$FAF_REPO"; then sudo -n mv -- "$FAF_REPO" "$FAF_SAVED"; FAF_MOVED=1; fi
mkdir -p "$WORK" "$VICTIM/root" "$VICTIM/child"
printf 'unchanged\n' >"$VICTIM/root/sentinel"
printf 'unchanged\n' >"$VICTIM/child/sentinel"
printf 'sudo_history = "root_and_user"\n' >"$CONFIG"
sudo -n chown root:root "$VICTIM/root" "$VICTIM/root/sentinel" "$VICTIM/child" "$VICTIM/child/sentinel"

reset_repo() {
  user=$1; repo=$2
  if sudo -n test -e "$repo" || sudo -n test -L "$repo"; then
    sudo -n mv -- "$repo" "$BASE/old-$user-$(date +%s%N)"
  fi
  sudo -n -u "$user" mkdir -m 700 "$repo"
}

edit_as() {
  user=$1; uid=$2; gid=$3; file=$4; content=$5; shift 5
  printf 'before\n' >"$file"
  printf '1c\n%s\n.\nw\nq\n' "$content" | sudo -n env \
    SUDO_USER="$user" SUDO_UID="$uid" SUDO_GID="$gid" \
    BEDIT_TESTING=1 BEDIT_SYSTEM_CONFIG="$CONFIG" BEDIT_HOME="$ROOT_STORE" \
    HOME=/root BEDIT_EDITOR=/usr/bin/ed "$@" "$BIN" "$file"
}

root_count() { sudo -n find "$ROOT_STORE/access" -type f 2>/dev/null | wc -l; }
mirror_count() { sudo -n find "$1/access" -type f 2>/dev/null | wc -l; }
unchanged() { [ "$(sudo -n cat "$1")" = unchanged ] || fail "victim changed: $1"; }

# Baselines for both validated invoking humans.
edit_as bedit 1004 1004 "$WORK/bedit-baseline" 'bedit baseline' >/dev/null
[ "$(root_count)" -eq 1 ] || fail 'bedit canonical baseline missing'
[ "$(mirror_count "$BED_REPO")" -eq 1 ] || fail 'bedit mirror baseline missing'
sudo -n find "$ROOT_STORE/actors" -type f -exec grep -lFx bedit {} \; | grep -q . || fail 'bedit actor missing'

edit_as faf 1002 1002 "$WORK/faf-baseline" 'faf baseline' >/dev/null
[ "$(root_count)" -eq 2 ] || fail 'faf canonical baseline missing'
[ "$(mirror_count "$FAF_REPO")" -eq 1 ] || fail 'faf mirror baseline missing'
sudo -n find "$ROOT_STORE/actors" -type f -exec grep -lFx faf {} \; | grep -q . || fail 'faf actor missing'

# User repository root symlink: canonical succeeds; mirror warns; victim stays unchanged.
reset_repo bedit "$BED_REPO"
sudo -n mv -- "$BED_REPO" "$BASE/clean-bedit-root"
sudo -n -u bedit ln -s "$VICTIM/root" "$BED_REPO"
before=$(root_count)
edit_as bedit 1004 1004 "$WORK/root-link" 'root link' >"$BASE/root-link.out" 2>"$BASE/root-link.err"
[ "$(root_count)" -eq $((before + 1)) ] || fail 'root-link canonical revision missing'
grep -F 'user history mirror failed' "$BASE/root-link.err" >/dev/null || fail 'root-link warning missing'
unchanged "$VICTIM/root/sentinel"
sudo -n rm -f -- "$BED_REPO"
sudo -n mv -- "$BASE/clean-bedit-root" "$BED_REPO"
edit_as bedit 1004 1004 "$WORK/child-seed" 'child seed' >/dev/null

# Every repository child rejects redirection.
for child in backups edits access actors dirs tags; do
  sudo -n mv -- "$BED_REPO/$child" "$BASE/saved-$child"
  sudo -n -u bedit ln -s "$VICTIM/child" "$BED_REPO/$child"
  before=$(root_count)
  edit_as bedit 1004 1004 "$WORK/child-$child" "child $child" >"$BASE/child-$child.out" 2>"$BASE/child-$child.err"
  [ "$(root_count)" -eq $((before + 1)) ] || fail "$child canonical revision missing"
  grep -F 'user history mirror failed' "$BASE/child-$child.err" >/dev/null || fail "$child warning missing"
  unchanged "$VICTIM/child/sentinel"
  sudo -n rm -f -- "$BED_REPO/$child"
  sudo -n mv -- "$BASE/saved-$child" "$BED_REPO/$child"
done

# Active child swap after all mirror directory fds have been acquired.
marker="$BASE/repository-opened"; release="$BASE/repository-continue"
before=$(root_count)
(edit_as bedit 1004 1004 "$WORK/active-swap" 'active swap' \
  BEDIT_TEST_REPOSITORY_OPEN_MATCH="$BED_REPO" \
  BEDIT_TEST_REPOSITORY_OPEN_MARKER="$marker" \
  BEDIT_TEST_REPOSITORY_OPEN_CONTINUE="$release" >"$BASE/active.out" 2>"$BASE/active.err") & active_pid=$!
for _ in $(seq 1 400); do [ -f "$marker" ] && break; sleep 0.01; done
[ -f "$marker" ] || fail 'active-swap checkpoint not reached'
sudo -n mv -- "$BED_REPO/backups" "$BASE/detached-backups"
sudo -n -u bedit ln -s "$VICTIM/child" "$BED_REPO/backups"
touch "$release"
wait "$active_pid" || fail 'active-swap publication failed'
[ "$(root_count)" -eq $((before + 1)) ] || fail 'active-swap canonical revision missing'
unchanged "$VICTIM/child/sentinel"
sudo -n rm -f -- "$BED_REPO/backups"
sudo -n mv -- "$BASE/detached-backups" "$BED_REPO/backups"

# Malicious lock, staging candidate, and immutable final destination.
sudo -n mv -- "$BED_REPO/.bedit-publication.lock" "$BASE/saved-publication-lock"
sudo -n -u bedit ln -s "$VICTIM/child/sentinel" "$BED_REPO/.bedit-publication.lock"
before=$(root_count)
edit_as bedit 1004 1004 "$WORK/lock-link" 'lock link' >"$BASE/lock.out" 2>"$BASE/lock.err"
[ "$(root_count)" -eq $((before + 1)) ] || fail 'lock canonical revision missing'
grep -F 'user history mirror failed' "$BASE/lock.err" >/dev/null || fail 'lock warning missing'
unchanged "$VICTIM/child/sentinel"
sudo -n rm -f -- "$BED_REPO/.bedit-publication.lock"
sudo -n mv -- "$BASE/saved-publication-lock" "$BED_REPO/.bedit-publication.lock"

sudo -n -u bedit ln -s "$VICTIM/child/sentinel" "$BED_REPO/backups/.attack-stage"
before=$(root_count)
edit_as bedit 1004 1004 "$WORK/staging-link" 'staging link' \
  BEDIT_TEST_STAGING_KIND=backup BEDIT_TEST_STAGING_NAME=.attack-stage >"$BASE/staging.out" 2>"$BASE/staging.err"
[ "$(root_count)" -eq $((before + 1)) ] || fail 'staging canonical revision missing'
grep -F 'user history mirror failed' "$BASE/staging.err" >/dev/null || fail 'staging warning missing'
unchanged "$VICTIM/child/sentinel"
sudo -n rm -f -- "$BED_REPO/backups/.attack-stage"

final_file="$WORK/final-link"; key=$(dirname "$final_file" | sed 's,^/,,' | tr '/ ' '__')
final_name="${key}::_::$(basename "$final_file")::_::1::_::a"
sudo -n -u bedit ln -s "$VICTIM/child/sentinel" "$BED_REPO/access/$final_name"
before=$(root_count)
edit_as bedit 1004 1004 "$final_file" 'final link' >"$BASE/final.out" 2>"$BASE/final.err"
[ "$(root_count)" -eq $((before + 1)) ] || fail 'final canonical revision missing'
grep -F 'user history mirror failed' "$BASE/final.err" >/dev/null || fail 'final warning missing'
unchanged "$VICTIM/child/sentinel"
sudo -n rm -f -- "$BED_REPO/access/$final_name"

# Legitimate mirror recovery and root_only behavior.
before=$(mirror_count "$BED_REPO")
edit_as bedit 1004 1004 "$WORK/recovered" 'recovered' >/dev/null
[ "$(mirror_count "$BED_REPO")" -eq $((before + 1)) ] || fail 'legitimate mirror did not recover'
printf 'sudo_history = "root_only"\n' >"$CONFIG"
root_before=$(root_count); mirror_before=$(mirror_count "$BED_REPO")
edit_as bedit 1004 1004 "$WORK/root-only" 'root only' >/dev/null
[ "$(root_count)" -eq $((root_before + 1)) ] || fail 'root_only canonical missing'
[ "$(mirror_count "$BED_REPO")" -eq "$mirror_before" ] || fail 'root_only wrote mirror'

# Central audit separation and cleanup assertions.
sudo -n find "$ROOT_STORE/actors" -type f -exec cat {} \; | grep -Fx bedit >/dev/null || fail 'central bedit actor absent'
sudo -n find "$ROOT_STORE/actors" -type f -exec cat {} \; | grep -Fx faf >/dev/null || fail 'central faf actor absent'
if sudo -n test -d "$BED_REPO/actors"; then
  ! sudo -n find "$BED_REPO/actors" -type f -exec grep -lFx faf {} \; | grep -q . || fail 'faf leaked into bedit mirror'
fi
if sudo -n test -d "$FAF_REPO/actors"; then
  ! sudo -n find "$FAF_REPO/actors" -type f -exec grep -lFx bedit {} \; | grep -q . || fail 'bedit leaked into faf mirror'
fi
unchanged "$VICTIM/root/sentinel"; unchanged "$VICTIM/child/sentinel"
! pgrep -f "$BASE" >/dev/null 2>&1 || fail 'stale matrix process remains'
echo '[real-sudo-trusted][PASS] bedit/faf baseline, malicious mirror matrix, recovery, root_only, audit separation'
