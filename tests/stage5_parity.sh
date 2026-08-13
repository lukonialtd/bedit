#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/bedit-stage5.XXXXXX)
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM
RUST=${BEDIT_RUST_BIN:-"$ROOT/target/debug/bedit-rust"}
# Historical fixture labels remain useful for normalization; execution is Rust.
PERL=$RUST

key() { printf '%s' "$1" | sed 's,^/,,' | sed 's,/,_,g; s,[^A-Za-z0-9._-],_,g'; }
fixture() {
  name=$1
  base="$TMP/$name"; store="$base/store"; local_dir="$base/local"; other="$base/other"
  mkdir -p "$store/access" "$store/backups" "$store/edits" "$store/dirs" "$store/tags" "$local_dir" "$other"
  k=$(key "$local_dir"); stem="$k::_::a.txt::_::"
  mkdir -p "$store/dirs/$k"; printf '%s\n' "$local_dir" > "$store/dirs/$k/.branch"
  printf '1600000000\t2020-09-13 12:26:40 +0000\t%s/a.txt\tvi\n' "$local_dir" > "$store/access/${stem}1::_::a"
  printf 'one\n' > "$store/backups/${stem}1::_::b"
  printf '%s' '--- base
+++ saved
@@ -1 +1 @@
-one
+two
' > "$store/edits/${stem}1::_::d"
  printf '1700000000\t2023-11-14 22:13:20 +0000\t%s/a.txt\ted\n' "$local_dir" > "$store/access/${stem}2::_::a"
  printf 'three\n' > "$store/backups/${stem}2::_::b"
  for spec in '1 a' '1 b' '1 d' '2 a' '2 b'; do
    set -- $spec; rev=$1; kind=$2
    case $kind in a) dir=access;; b) dir=backups;; d) dir=edits;; esac
    ln -s "$store/$dir/${stem}$rev::_::$kind" "$store/dirs/$k/a.txt::_::$rev::_::$kind"
  done
  printf 'known good\n' > "$store/tags/${stem}1::_::t"
  printf 'latest\n' > "$store/tags/${stem}2::_::t"
  printf 'three\n' > "$local_dir/a.txt"
  printf 'untracked\n' > "$local_dir/untracked.txt"
  printf 'elsewhere\n' > "$other/a.txt"
}

run() {
  impl=$1 base=$2 name=$3; shift 3
  set +e
  (cd "$base/local" && BEDIT_HOME="$base/store" HOME="$base" TZ=UTC LC_ALL=C "$impl" "$@") >"$base/$name.out" 2>"$base/$name.err"
  printf '%s' "$?" >"$base/$name.rc"
  set -e
}
expect() { [ "$1" = "$2" ] || { echo "[stage5][FAIL] ${3-case}: expected '$2', got '$1'" >&2; exit 1; }; }

# Establish deterministic active-Perl boundary behavior before Rust comparison.
fixture perl-tag
P="$TMP/perl-tag"
run "$PERL" "$P" latest -tag a.txt '  latest replacement  '
expect "$(cat "$P/latest.rc")" 0; if [ -s "$P/latest.err" ]; then cat "$P/latest.err" >&2; exit 1; fi
grep -Fx "bedit: tagged $P/local/a.txt rev 2: latest replacement" "$P/latest.out" >/dev/null
grep -Fx 'latest replacement' "$P/store/tags/$(key "$P/local")::_::a.txt::_::2::_::t" >/dev/null
run "$PERL" "$P" explicit -tag a.txt 1 multi word tag
grep -Fx "bedit: tagged $P/local/a.txt rev 1: multi word tag" "$P/explicit.out" >/dev/null
run "$PERL" "$P" empty -tag a.txt '   '; expect "$(cat "$P/empty.rc")" 25; grep -F 'usage: bedit -tag FILE TAG' "$P/empty.err" >/dev/null
run "$PERL" "$P" badrev -tag a.txt 99 nope; expect "$(cat "$P/badrev.rc")" 2 tag-badrev; grep -Fx 'Revision not found' "$P/badrev.err" >/dev/null
run "$PERL" "$P" missing -tag missing.txt nope; expect "$(cat "$P/missing.rc")" 1; [ ! -s "$P/missing.err" ]
run "$PERL" "$P" untracked -tag untracked.txt nope; expect "$(cat "$P/untracked.rc")" 1; [ ! -s "$P/untracked.err" ]
! grep "$(printf '\033')" "$P/latest.out" >/dev/null
BEDIT_COLOR=1 run "$PERL" "$P" color -tag a.txt 1 yellow words
! grep "$(printf '\033')" "$P/color.out" >/dev/null
chmod 500 "$P/store/tags"
chmod 400 "$P/store/tags"/*
run "$PERL" "$P" writefail -tag a.txt 1 cannot-write
test "$(cat "$P/writefail.rc")" -ne 0; grep -Fx 'cannot write tag' "$P/writefail.err" >/dev/null
chmod 700 "$P/store/tags"; chmod 600 "$P/store/tags"/*

fixture perl-restore
P="$TMP/perl-restore"
run "$PERL" "$P" backup -rb a.txt 1
expect "$(cat "$P/backup.rc")" 0; grep -Fx 'one' "$P/local/a.txt" >/dev/null
grep -F "restored $P/local/a.txt from rev 1 as new rev 3" "$P/backup.out" >/dev/null
run "$PERL" "$P" invalid -r a.txt 99; expect "$(cat "$P/invalid.rc")" 2 restore-invalid; grep -Fx 'Revision not found' "$P/invalid.err" >/dev/null
printf 'one\n' > "$P/local/a.txt"
run "$PERL" "$P" diffmode -rd a.txt 1
expect "$(cat "$P/diffmode.rc")" 0; grep -Fx 'two' "$P/local/a.txt" >/dev/null

fixture perl-goto
P="$TMP/perl-goto"
run "$PERL" "$P" goto -goto a.txt known good
expect "$(cat "$P/goto.rc")" 0; grep -Fx 'two' "$P/local/a.txt" >/dev/null
grep -F "from tag 'known good' (rev 1) as new rev 3" "$P/goto.out" >/dev/null
run "$PERL" "$P" missing -goto a.txt absent; expect "$(cat "$P/missing.rc")" 255 goto-missing; grep -Fx 'Tag not found' "$P/missing.err" >/dev/null

if [ -z "$RUST" ]; then
  echo '[stage5] perl boundary complete'
  exit 0
fi

# Exact parity slices use fresh equivalent fixtures.
for impl in perl rust; do
  fixture "$impl-basic"
  base="$TMP/$impl-basic"
  bin=$PERL; [ "$impl" = rust ] && bin=$RUST
  run "$bin" "$base" tag -tag a.txt 1 checkpoint
  run "$bin" "$base" restore -rbd a.txt 1
  run "$bin" "$base" retag -tag a.txt 1 known-good
  run "$bin" "$base" goto -goto a.txt known-good
done

# Additional mutating mode and error coverage against Rust.
fixture rust-modes
M="$TMP/rust-modes"; printf 'one\n' > "$M/local/a.txt"
run "$RUST" "$M" diffmode -rd a.txt 1
expect "$(cat "$M/diffmode.rc")" 0 rust-diff-mode; grep -Fx 'two' "$M/local/a.txt" >/dev/null
run "$RUST" "$M" backup-only -rbd a.txt 2
expect "$(cat "$M/backup-only.rc")" 0 rust-backup-only; grep -Fx 'three' "$M/local/a.txt" >/dev/null
run "$RUST" "$M" badrev -r a.txt 99
expect "$(cat "$M/badrev.rc")" 2 rust-badrev; grep -Fx 'Revision not found' "$M/badrev.err" >/dev/null
run "$RUST" "$M" untracked -r untracked.txt 1
expect "$(cat "$M/untracked.rc")" 1 rust-untracked; [ ! -s "$M/untracked.err" ]

fixture rust-corrupt
C="$TMP/rust-corrupt"; printf 'not a patch\n' > "$C/store/edits/$(key "$C/local")::_::a.txt::_::1::_::d"
before=$(cat "$C/local/a.txt"); run "$RUST" "$C" corrupt -rbd a.txt 1
test "$(cat "$C/corrupt.rc")" -ne 0; expect "$(cat "$C/local/a.txt")" "$before" corrupt-live

fixture rust-write-fail
W="$TMP/rust-write-fail"; chmod 500 "$W/local"
run "$RUST" "$W" writefail -rbd a.txt 1
test "$(cat "$W/writefail.rc")" -ne 0; grep -Fx 'three' "$W/local/a.txt" >/dev/null
chmod 700 "$W/local"

fixture rust-tag-errors
T="$TMP/rust-tag-errors"; chmod 500 "$T/store/tags"
run "$RUST" "$T" writefail -tag a.txt 1 cannot-write
test "$(cat "$T/writefail.rc")" -ne 0; grep -Fx 'cannot write tag' "$T/writefail.err" >/dev/null
chmod 700 "$T/store/tags"
BEDIT_COLOR=1 run "$RUST" "$T" color -tag a.txt 1 plain-output
! grep "$(printf '\033')" "$T/color.out" >/dev/null
run "$RUST" "$T" malformed -tag a.txt
test "$(cat "$T/malformed.rc")" -ne 0; grep -F 'usage: bedit -tag FILE TAG' "$T/malformed.err" >/dev/null
run "$RUST" "$T" latest -tag a.txt default latest
grep -F 'rev 2: default latest' "$T/latest.out" >/dev/null
run "$RUST" "$T" goto-latest -goto a.txt default latest
grep -F "from tag 'default latest' (rev 2)" "$T/goto-latest.out" >/dev/null
run "$RUST" "$T" restore-malformed -r
test "$(cat "$T/restore-malformed.rc")" -ne 0; grep -F 'RESTORE:' "$T/restore-malformed.err" >/dev/null
run "$RUST" "$T" goto-malformed -goto a.txt
test "$(cat "$T/goto-malformed.rc")" -ne 0; grep -F 'usage: bedit -goto FILE TAG' "$T/goto-malformed.err" >/dev/null

# Duplicate tags retain legacy ambiguity; the deterministic Rust scan selects the
# first revision while the Perl reference is allowed filesystem enumeration order.
printf 'duplicate\n' > "$T/store/tags/$(key "$T/local")::_::a.txt::_::1::_::t"
printf 'duplicate\n' > "$T/store/tags/$(key "$T/local")::_::a.txt::_::2::_::t"
run "$RUST" "$T" duplicate -goto a.txt duplicate
grep -F "from tag 'duplicate' (rev 1)" "$T/duplicate.out" >/dev/null
for case in tag restore retag goto; do
  sed "s,$TMP/perl-basic,$TMP/BASE,g" "$TMP/perl-basic/$case.out" > "$TMP/perl-$case.norm"
  sed "s,$TMP/rust-basic,$TMP/BASE,g" "$TMP/rust-basic/$case.out" > "$TMP/rust-$case.norm"
  cmp "$TMP/perl-$case.norm" "$TMP/rust-$case.norm"
  cmp "$TMP/perl-basic/$case.err" "$TMP/rust-basic/$case.err"
  cmp "$TMP/perl-basic/$case.rc" "$TMP/rust-basic/$case.rc"
done

# Approved safety contract: preserve drift first, then publish restored state.
fixture rust-safety
S="$TMP/rust-safety"; printf 'unsaved live\n' > "$S/local/a.txt"
run "$RUST" "$S" safe -rbd a.txt 1
expect "$(cat "$S/safe.rc")" 0; grep -Fx 'two' "$S/local/a.txt" >/dev/null
BEDIT_HOME="$S/store" HOME="$S" "$RUST" -gbd "$S/local/a.txt" 3 | tail -n 1 | grep -Fx 'unsaved live' >/dev/null
BEDIT_HOME="$S/store" HOME="$S" "$RUST" -gbd "$S/local/a.txt" 4 | tail -n 1 | grep -Fx 'two' >/dev/null

# Goto uses the same defensive capture path.
fixture rust-goto-safety
G="$TMP/rust-goto-safety"; printf 'goto drift\n' > "$G/local/a.txt"
run "$RUST" "$G" safe -goto a.txt known good
expect "$(cat "$G/safe.rc")" 0 goto-safety; grep -Fx 'two' "$G/local/a.txt" >/dev/null
BEDIT_HOME="$G/store" HOME="$G" "$RUST" -gbd "$G/local/a.txt" 3 | tail -n 1 | grep -Fx 'goto drift' >/dev/null
BEDIT_HOME="$G/store" HOME="$G" "$RUST" -gbd "$G/local/a.txt" 4 | tail -n 1 | grep -Fx 'two' >/dev/null

# diff(1) failure must preserve a useful backup-only sync revision and warn.
fixture rust-diff-fail
S="$TMP/rust-diff-fail"; printf 'unsaved fallback\n' > "$S/local/a.txt"
mkdir -p "$S/shims"; printf '#!/bin/sh\nexit 2\n' > "$S/shims/diff"; chmod 755 "$S/shims/diff"
set +e
(cd "$S/local" && PATH="$S/shims:/usr/bin:/bin" BEDIT_HOME="$S/store" HOME="$S" "$RUST" -rbd a.txt 1) >"$S/fallback.out" 2>"$S/fallback.err"
rc=$?
set -e
expect "$rc" 0; grep -i 'backup-only' "$S/fallback.err" >/dev/null
[ ! -e "$S/store/edits/$(key "$S/local")::_::a.txt::_::3::_::d" ]
BEDIT_HOME="$S/store" HOME="$S" "$RUST" -gbd "$S/local/a.txt" 3 | tail -n 1 | grep -Fx 'unsaved fallback' >/dev/null

# Preservation failure is fail-closed.
fixture rust-fail-closed
S="$TMP/rust-fail-closed"; printf 'must survive\n' > "$S/local/a.txt"; chmod 500 "$S/store/access"
run "$RUST" "$S" closed -rbd a.txt 1
test "$(cat "$S/closed.rc")" -ne 0; grep -Fx 'must survive' "$S/local/a.txt" >/dev/null

# Strict local-first: no same-basename fallback for state mutations.
fixture rust-local
S="$TMP/rust-local"; mv "$S/local/a.txt" "$S/local/gone.txt"
run "$RUST" "$S" missing -goto a.txt known good
expect "$(cat "$S/missing.rc")" 1; [ ! -s "$S/missing.err" ]

# Perl reads Rust-created tags and revisions; Rust renders them again.
BEDIT_HOME="$TMP/rust-basic/store" HOME="$TMP/rust-basic" "$PERL" -h "$TMP/rust-basic/local/a.txt" > "$TMP/interop-history.out"
grep -F 'known-good' "$TMP/interop-history.out" >/dev/null
BEDIT_HOME="$TMP/rust-basic/store" HOME="$TMP/rust-basic" "$PERL" -gbd "$TMP/rust-basic/local/a.txt" 4 | tail -n 1 | grep -Fx 'two' >/dev/null
BEDIT_HOME="$TMP/rust-basic/store" HOME="$TMP/rust-basic" "$RUST" -gbd "$TMP/rust-basic/local/a.txt" 4 | tail -n 1 | grep -Fx 'two' >/dev/null

echo '[stage5] parity complete'
