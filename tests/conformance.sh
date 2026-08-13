#!/bin/sh
set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TEST_ROOT=$(mktemp -d /tmp/bedit-conformance.XXXXXX)
STORE="$TEST_ROOT/store"
WORK="$TEST_ROOT/work"
SHIMS="$TEST_ROOT/shims"

cleanup() {
  rm -rf "$TEST_ROOT"
}
trap cleanup EXIT HUP INT TERM

fail() {
  echo "[conformance][FAIL] $1" >&2
  exit 1
}

assert_contains() {
  grep -F -- "$2" "$1" >/dev/null 2>&1 || fail "missing '$2' in $1"
}

assert_count() {
  actual=$(find "$1" -maxdepth 1 -type f -name "$2" | wc -l | tr -d ' ')
  [ "$actual" = "$3" ] || fail "expected $3 matches for $2 in $1, got $actual"
}

mkdir -p "$STORE" "$WORK" "$SHIMS"
export BEDIT_HOME="$STORE"
export HOME="$TEST_ROOT"

printf 'before\n' > "$WORK/a.txt"
"$REPO_ROOT/bin/bed" "$WORK/a.txt" >"$TEST_ROOT/edit.out" 2>&1 <<'EOF'
1c
after
.
w
q
EOF

assert_contains "$TEST_ROOT/edit.out" "bedit: accessed and edited a.txt, revision 1"
assert_count "$STORE/access" '*::_::a.txt::_::1::_::a' 1
assert_count "$STORE/backups" '*::_::a.txt::_::1::_::b' 1
assert_count "$STORE/edits" '*::_::a.txt::_::1::_::d' 1

access_file=$(find "$STORE/access" -maxdepth 1 -type f -name '*::_::a.txt::_::1::_::a')
[ "$(awk -F '\t' '{ print NF }' "$access_file")" = 4 ] || fail "access record is not four tab-separated fields"
[ "$(awk -F '\t' '{ print $3 }' "$access_file")" = "$WORK/a.txt" ] || fail "access record path mismatch"

backup_file=$(find "$STORE/backups" -maxdepth 1 -type f -name '*::_::a.txt::_::1::_::b')
[ "$(cat "$backup_file")" = before ] || fail "normal revision backup is not the pre-save state"
"$REPO_ROOT/bin/bedit" -gbd "$WORK/a.txt" 1 >"$TEST_ROOT/rendered.out"
assert_contains "$TEST_ROOT/rendered.out" "TYPE: rendered"
assert_contains "$TEST_ROOT/rendered.out" "after"

# Force only the diff utility to fail. The real editor and cp remain available.
printf '#!/bin/sh\nexit 2\n' > "$SHIMS/diff"
chmod 755 "$SHIMS/diff"
printf 'after\n' > "$WORK/failure.txt"
PATH="$SHIMS:/usr/bin:/bin" BEDIT_EDITOR=/usr/bin/ed \
  "$REPO_ROOT/bin/bed" "$WORK/failure.txt" >"$TEST_ROOT/failure.out" 2>&1 <<'EOF'
1c
preserved
.
w
q
EOF

assert_contains "$TEST_ROOT/failure.out" "bedit: warning: diff failed for failure.txt; saved backup-only revision 1"
assert_count "$STORE/backups" '*::_::failure.txt::_::1::_::b' 1
assert_count "$STORE/edits" '*::_::failure.txt::_::1::_::d' 0
failure_backup=$(find "$STORE/backups" -maxdepth 1 -type f -name '*::_::failure.txt::_::1::_::b')
[ "$(cat "$failure_backup")" = preserved ] || fail "backup-only revision did not preserve live content"

echo '[conformance] complete'
