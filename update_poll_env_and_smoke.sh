#!/usr/bin/env bash
set -u

TS=$(date +%Y%m%d-%H%M%S)

for f in bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs; do
  [ -f "$f" ] && cp -p "$f" "$f.pollenv.$TS"
done

cp -p smoke_test.sh "smoke_test.sh.pollenv.$TS" 2>/dev/null || true

python3 - <<'PY'
from pathlib import Path

# ------------------------------------------------------------
# 1) make watcher poll interval overridable for smoke tests
# ------------------------------------------------------------
for fn in ["bin/bed","bin/bvi","bin/bnano","bin/bpico","bin/bemacs"]:
    p = Path(fn)
    if not p.exists():
        continue
    s = p.read_text()

    if "BEDIT_POLL_SECS" not in s:
        s = s.replace(
"""load_config(expand_home_path('~/.bedit'));

for my $d ($C{Access},$C{Backups},$C{Edits},$C{Dirs}) {
""",
"""load_config(expand_home_path('~/.bedit'));

my $POLL_SECS = 0.02;
if (defined $ENV{BEDIT_POLL_SECS} && $ENV{BEDIT_POLL_SECS} =~ /^\\d*\\.?\\d+$/) {
  $POLL_SECS = $ENV{BEDIT_POLL_SECS};
}

for my $d ($C{Access},$C{Backups},$C{Edits},$C{Dirs}) {
""",
            1
        )

    s = s.replace(
        "    select(undef, undef, undef, 0.02);",
        "    select(undef, undef, undef, $POLL_SECS);"
    )
    s = s.replace(
        "    select(undef, undef, undef, 0.10);",
        "    select(undef, undef, undef, $POLL_SECS);"
    )
    s = s.replace(
        "    select(undef, undef, undef, 0.25);",
        "    select(undef, undef, undef, $POLL_SECS);"
    )

    p.write_text(s)

# ------------------------------------------------------------
# 2) updated smoke test for latest feature set
# ------------------------------------------------------------
smoke = r'''#!/bin/sh
set -u

SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
TEST_ROOT=$(mktemp -d /tmp/bedit-v10.9.3.XXXXXX)
TEST_STORE="$TEST_ROOT/repo"
TMP_DIR="$TEST_ROOT/tmp"

mkdir -p "$TEST_STORE" "$TMP_DIR" "$TEST_ROOT/one" "$TEST_ROOT/two"

export BEDIT_HOME="$TEST_STORE"
export HOME="$TEST_ROOT"

cleanup() {
  rm -rf "$TEST_ROOT"
}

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
  grep -F -- "$needle" "$file" >/dev/null 2>&1 || fail "missing '$needle' in $file"
}

assert_not_contains() {
  file="$1"
  needle="$2"
  grep -F -- "$needle" "$file" >/dev/null 2>&1 && fail "unexpected '$needle' in $file"
  true
}

assert_rev_count() {
  file="$1"
  path="$2"
  expected="$3"
  actual=$(grep -F -- "$path" "$file" | wc -l | tr -d ' ')
  [ "$actual" = "$expected" ] || fail "unexpected revision count for $path: got $actual expected $expected"
}

printf 'one\n' > "$TEST_ROOT/one/a.txt"
printf 'other\n' > "$TEST_ROOT/two/a.txt"
printf 'logline\n' > "$TEST_ROOT/one/app.log"

echo '[smoke] verify command resolution'
command -v "$SELF_DIR/bin/bedit" >/dev/null 2>&1 || fail "missing $SELF_DIR/bin/bedit"
command -v "$SELF_DIR/bin/bed"   >/dev/null 2>&1 || fail "missing $SELF_DIR/bin/bed"
command -v "$SELF_DIR/bin/bvi"   >/dev/null 2>&1 || fail "missing $SELF_DIR/bin/bvi"

run_and_capture '[smoke] edit one/a.txt to two' "$TMP_DIR/edit1.out" \
  "$SELF_DIR/bin/bed" "$TEST_ROOT/one/a.txt" <<'EOF_SMOKE_ED1'
1c
two
.
w
q
EOF_SMOKE_ED1
assert_file_equals "$TEST_ROOT/one/a.txt" "two"
assert_contains "$TMP_DIR/edit1.out" "bedit: accessed and edited a.txt, revision 1"

run_and_capture '[smoke] edit one/a.txt to three' "$TMP_DIR/edit2.out" \
  "$SELF_DIR/bin/bed" "$TEST_ROOT/one/a.txt" <<'EOF_SMOKE_ED2'
1c
three
.
w
q
EOF_SMOKE_ED2
assert_file_equals "$TEST_ROOT/one/a.txt" "three"
assert_contains "$TMP_DIR/edit2.out" "bedit: accessed and edited a.txt, revision 2"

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
assert_contains "$TMP_DIR/history_all.out" "REV"
assert_contains "$TMP_DIR/history_all.out" "WHEN"
assert_contains "$TMP_DIR/history_all.out" "$TEST_ROOT/one/a.txt"
assert_not_contains "$TMP_DIR/history_all.out" "/root/a.txt"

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

echo "local drift" >> "$TEST_ROOT/one/a.txt"
run_and_capture '[smoke] diff rev 2 vs live' "$TMP_DIR/diff_2_live.out" \
  "$SELF_DIR/bin/bedit" -d "$TEST_ROOT/one/a.txt" 2
assert_contains "$TMP_DIR/diff_2_live.out" "@live"
assert_contains "$TMP_DIR/diff_2_live.out" "+local drift"

printf 'three\n' > "$TEST_ROOT/one/a.txt"

run_and_capture '[smoke] tag latest rev' "$TMP_DIR/tag_latest.out" \
  "$SELF_DIR/bin/bedit" -tag "$TEST_ROOT/one/a.txt" "this worked"
assert_contains "$TMP_DIR/tag_latest.out" "bedit: tagged $TEST_ROOT/one/a.txt rev 2: this worked"

echo "break it" >> "$TEST_ROOT/one/a.txt"

run_and_capture '[smoke] goto tag' "$TMP_DIR/goto_tag.out" \
  "$SELF_DIR/bin/bedit" -goto "$TEST_ROOT/one/a.txt" "this worked"
assert_contains "$TMP_DIR/goto_tag.out" "bedit: restored $TEST_ROOT/one/a.txt from tag 'this worked' (rev 2) as new rev 3"
assert_file_equals "$TEST_ROOT/one/a.txt" "three"

run_and_capture '[smoke] history shows tag' "$TMP_DIR/history_tagged.out" \
  "$SELF_DIR/bin/bedit" -h "$TEST_ROOT/one/a.txt"
assert_contains "$TMP_DIR/history_tagged.out" "this worked"

run_and_capture '[smoke] restore backup rev 1' "$TMP_DIR/restore_backup.out" \
  "$SELF_DIR/bin/bedit" -rb "$TEST_ROOT/one/a.txt" 1
assert_file_equals "$TEST_ROOT/one/a.txt" "one"

run_and_capture '[smoke] restore rendered rev 2' "$TMP_DIR/restore_rendered.out" \
  "$SELF_DIR/bin/bedit" -rbd "$TEST_ROOT/one/a.txt" 2
assert_file_equals "$TEST_ROOT/one/a.txt" "three"

run_and_capture '[smoke] ls default' "$TMP_DIR/ls_default.out" \
  "$SELF_DIR/bin/bedit" -ls
assert_contains "$TMP_DIR/ls_default.out" "$TEST_ROOT/one/a.txt"
assert_contains "$TMP_DIR/ls_default.out" "EDIT"
assert_contains "$TMP_DIR/ls_default.out" "USER"

run_and_capture '[smoke] ls by file' "$TMP_DIR/ls_file.out" \
  "$SELF_DIR/bin/bedit" -lsf
assert_contains "$TMP_DIR/ls_file.out" "$TEST_ROOT/one/a.txt"

run_and_capture '[smoke] ls by user' "$TMP_DIR/ls_user.out" \
  "$SELF_DIR/bin/bedit" -lsu
assert_contains "$TMP_DIR/ls_user.out" "root"

run_and_capture '[smoke] ls grouped' "$TMP_DIR/ls_group.out" \
  "$SELF_DIR/bin/bedit" -lsg
assert_contains "$TMP_DIR/ls_group.out" "FILE:"
assert_contains "$TMP_DIR/ls_group.out" "$TEST_ROOT/one/a.txt"

# scripted vi save watcher test: use very tight polling only in smoke
printf 'seed\n' > "$TEST_ROOT/two/a.txt"
run_and_capture '[smoke] bvi scripted multi-save' "$TMP_DIR/bvi_multisave.out" \
  env BEDIT_POLL_SECS=0.001 "$SELF_DIR/bin/bvi" \
    -c 'normal G' \
    -c 'normal A# run A #' \
    -c 'w' \
    -c 'normal A# run B #' \
    -c 'w' \
    -c 'normal A# run C #' \
    -c 'wq' \
    "$TEST_ROOT/two/a.txt"

run_and_capture '[smoke] history bvi file' "$TMP_DIR/history_bvi.out" \
  "$SELF_DIR/bin/bedit" -h "$TEST_ROOT/two/a.txt"
assert_contains "$TMP_DIR/history_bvi.out" "$TEST_ROOT/two/a.txt"
assert_contains "$TMP_DIR/history_bvi.out" "vi"
assert_contains "$TMP_DIR/bvi_multisave.out" "bedit: accessed and edited a.txt, revision"
assert_rev_count "$TMP_DIR/history_bvi.out" "$TEST_ROOT/two/a.txt" 2

echo '[smoke] ensure app.log absent from repo'
find "$TEST_STORE" -type f > "$TMP_DIR/store_files.out" || fail "find store files"
cat "$TMP_DIR/store_files.out"
grep 'app.log' "$TMP_DIR/store_files.out" >/dev/null 2>&1 && fail "app.log leaked into repo"

echo '[smoke] filesystem contents before cleanup'
find "$TEST_ROOT" || fail "find test root"

cleanup
echo '[smoke] complete'
'''
Path("smoke_test.sh").write_text(smoke)
PY

chmod +x bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs smoke_test.sh
echo "[patched] poll env support + updated smoke test"
