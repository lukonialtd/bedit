#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

cp -p smoke_test.sh "smoke_test.sh.bak.$TS"
echo "[backup] smoke_test.sh -> smoke_test.sh.bak.$TS"

cat > smoke_test.sh <<'SMOKE'
#!/bin/sh
set -u

SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
TEST_ROOT=$(mktemp -d /tmp/bedit-v10.1.6.XXXXXX)
TEST_STORE="$TEST_ROOT/repo"
TMP_DIR="$TEST_ROOT/tmp"

mkdir -p "$TEST_STORE" "$TMP_DIR" "$TEST_ROOT/one" "$TEST_ROOT/two"

export BEDIT_HOME="$TEST_STORE"
export HOME="$TEST_ROOT"

fail() {
  echo "[smoke][FAIL] $1"
  echo "[smoke] keeping test root for inspection: $TEST_ROOT"
  exit 1
}

run_and_capture() {
  label="$1"
  outfile="$2"
  shift 2
  echo "$label"
  "$@" >"$outfile" 2>&1 || {
    cat "$outfile"
    fail "$label"
  }
  cat "$outfile"
}

assert_file_equals() {
  path="$1"
  expected="$2"
  actual=$(cat "$path" 2>/dev/null || true)
  [ "$actual" = "$expected" ] || fail "unexpected contents in $path: got '$actual' expected '$expected'"
}

assert_contains() {
  file="$1"
  needle="$2"
  grep -F "$needle" "$file" >/dev/null 2>&1 || fail "missing '$needle' in $file"
}

assert_not_contains() {
  file="$1"
  needle="$2"
  grep -F "$needle" "$file" >/dev/null 2>&1 && fail "unexpected '$needle' in $file"
  true
}

printf 'one\n' > "$TEST_ROOT/one/a.txt"
printf 'other\n' > "$TEST_ROOT/two/a.txt"
printf 'logline\n' > "$TEST_ROOT/one/app.log"

echo '[smoke] verify command resolution'
command -v "$SELF_DIR/bin/bedit" >/dev/null 2>&1 || fail "missing $SELF_DIR/bin/bedit"
command -v "$SELF_DIR/bin/bed"   >/dev/null 2>&1 || fail "missing $SELF_DIR/bin/bed"

run_and_capture '[smoke] edit one/a.txt to two' "$TMP_DIR/edit1.out" \
  "$SELF_DIR/bin/bed" "$TEST_ROOT/one/a.txt" <<'EOF_SMOKE_ED1'
1c
two
.
w
q
EOF_SMOKE_ED1
assert_file_equals "$TEST_ROOT/one/a.txt" "two"

run_and_capture '[smoke] edit one/a.txt to three' "$TMP_DIR/edit2.out" \
  "$SELF_DIR/bin/bed" "$TEST_ROOT/one/a.txt" <<'EOF_SMOKE_ED2'
1c
three
.
w
q
EOF_SMOKE_ED2
assert_file_equals "$TEST_ROOT/one/a.txt" "three"

run_and_capture '[smoke] excluded log edit' "$TMP_DIR/edit3.out" \
  "$SELF_DIR/bin/bed" "$TEST_ROOT/one/app.log" <<'EOF_SMOKE_ED3'
1c
logline2
.
w
q
EOF_SMOKE_ED3
assert_file_equals "$TEST_ROOT/one/app.log" "logline2"

run_and_capture '[smoke] history all' "$TMP_DIR/history_all.out" \
  "$SELF_DIR/bin/bedit" -h
assert_contains "$TMP_DIR/history_all.out" "$TEST_ROOT/one/a.txt"
assert_not_contains "$TMP_DIR/history_all.out" "/root/a.txt"
assert_not_contains "$TMP_DIR/history_all.out" "/root/two/a.txt"

run_and_capture '[smoke] history file' "$TMP_DIR/history_file.out" \
  "$SELF_DIR/bin/bedit" -h a.txt
assert_contains "$TMP_DIR/history_file.out" "$TEST_ROOT/one/a.txt"
assert_not_contains "$TMP_DIR/history_file.out" "$TEST_ROOT/two/a.txt"

run_and_capture '[smoke] get latest backup' "$TMP_DIR/get_latest.out" \
  "$SELF_DIR/bin/bedit" -g "$TEST_ROOT/one/a.txt"
assert_contains "$TMP_DIR/get_latest.out" "REV:"
assert_contains "$TMP_DIR/get_latest.out" "TYPE:"
assert_contains "$TMP_DIR/get_latest.out" "two"

run_and_capture '[smoke] get explicit backup rev 1' "$TMP_DIR/get_rev1_backup.out" \
  "$SELF_DIR/bin/bedit" -gb "$TEST_ROOT/one/a.txt" 1
assert_contains "$TMP_DIR/get_rev1_backup.out" "REV: 1"
assert_contains "$TMP_DIR/get_rev1_backup.out" "TYPE: backup"
assert_contains "$TMP_DIR/get_rev1_backup.out" "one"

run_and_capture '[smoke] get explicit diff rev 2' "$TMP_DIR/get_rev2_diff.out" \
  "$SELF_DIR/bin/bedit" -gd "$TEST_ROOT/one/a.txt" 2
assert_contains "$TMP_DIR/get_rev2_diff.out" "REV: 2"
assert_contains "$TMP_DIR/get_rev2_diff.out" "TYPE: diff"
assert_contains "$TMP_DIR/get_rev2_diff.out" "+three"
assert_contains "$TMP_DIR/get_rev2_diff.out" "-two"

run_and_capture '[smoke] get rendered rev 2' "$TMP_DIR/get_rev2_rendered.out" \
  "$SELF_DIR/bin/bedit" -gbd "$TEST_ROOT/one/a.txt" 2
assert_contains "$TMP_DIR/get_rev2_rendered.out" "REV: 2"
assert_contains "$TMP_DIR/get_rev2_rendered.out" "TYPE: rendered"
assert_contains "$TMP_DIR/get_rev2_rendered.out" "three"

run_and_capture '[smoke] grouped search all revs' "$TMP_DIR/search_all.out" \
  "$SELF_DIR/bin/bedit" -s one
assert_contains "$TMP_DIR/search_all.out" "FILE: $TEST_ROOT/one/a.txt"
assert_contains "$TMP_DIR/search_all.out" "rev 1 backup:"
assert_contains "$TMP_DIR/search_all.out" "rev 1 diff:"

run_and_capture '[smoke] grouped search file all revs' "$TMP_DIR/search_file.out" \
  "$SELF_DIR/bin/bedit" -s "$TEST_ROOT/one/a.txt" three
assert_contains "$TMP_DIR/search_file.out" "FILE: $TEST_ROOT/one/a.txt"
assert_contains "$TMP_DIR/search_file.out" "rev 2 diff:"

run_and_capture '[smoke] where' "$TMP_DIR/where.out" \
  "$SELF_DIR/bin/bedit" -w a.txt
assert_contains "$TMP_DIR/where.out" "$TEST_ROOT/one/a.txt"
assert_not_contains "$TMP_DIR/where.out" "$TEST_ROOT/two/a.txt"

run_and_capture '[smoke] diff 1 2' "$TMP_DIR/diff_1_2.out" \
  "$SELF_DIR/bin/bedit" -d "$TEST_ROOT/one/a.txt" 1 2
assert_contains "$TMP_DIR/diff_1_2.out" "-one"
assert_contains "$TMP_DIR/diff_1_2.out" "+two"

run_and_capture '[smoke] restore backup rev 1' "$TMP_DIR/restore_backup.out" \
  "$SELF_DIR/bin/bedit" -rb "$TEST_ROOT/one/a.txt" 1
assert_file_equals "$TEST_ROOT/one/a.txt" "one"

run_and_capture '[smoke] restore rendered rev 2' "$TMP_DIR/restore_rendered.out" \
  "$SELF_DIR/bin/bedit" -rbd "$TEST_ROOT/one/a.txt" 2
assert_file_equals "$TEST_ROOT/one/a.txt" "three"

echo '[smoke] ensure app.log absent from repo'
find "$TEST_STORE" -type f > "$TMP_DIR/store_files.out" || fail "find store files"
cat "$TMP_DIR/store_files.out"
grep 'app.log' "$TMP_DIR/store_files.out" >/dev/null 2>&1 && fail "app.log leaked into repo"

echo '[smoke] filesystem contents before cleanup'
find "$TEST_ROOT" || fail "find test root"

rm -rf "$TEST_ROOT"
echo '[smoke] complete'
SMOKE

chmod 755 smoke_test.sh

echo
echo "[verify] shell syntax"
sh -n smoke_test.sh
echo
echo "[verify] first 120 lines"
sed -n '1,120p' smoke_test.sh
