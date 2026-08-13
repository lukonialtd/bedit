#!/usr/bin/env bash
set -u

TS=$(date +%Y%m%d-%H%M%S)
cp -p smoke_test.sh "smoke_test.sh.expected-errors.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("smoke_test.sh")
s = p.read_text()

old = r'''echo '[smoke] local missing file error'
run_and_capture '[smoke] missing local file' "$TMP_DIR/missing_local.out" \
  "$SELF_DIR/bin/bedit" -g does_not_exist.txt || true
assert_contains "$TMP_DIR/missing_local.out" "There is no does_not_exist.txt"

echo '[smoke] local file not in repo'
printf 'hello\n' > "$TEST_ROOT/one/newfile.txt"
run_and_capture '[smoke] not in repo' "$TMP_DIR/not_in_repo.out" \
  "$SELF_DIR/bin/bedit" -g "$TEST_ROOT/one/newfile.txt" || true
assert_contains "$TMP_DIR/not_in_repo.out" "does not exist in the bedit repo"'''

new = r'''echo '[smoke] local missing file error'
echo '[smoke] missing local file'
"$SELF_DIR/bin/bedit" -g does_not_exist.txt >"$TMP_DIR/missing_local.out" 2>&1
rc=$?
cat "$TMP_DIR/missing_local.out"
[ "$rc" -ne 0 ] || fail "missing local file unexpectedly succeeded"
assert_contains "$TMP_DIR/missing_local.out" "There is no does_not_exist.txt"

echo '[smoke] local file not in repo'
printf 'hello\n' > "$TEST_ROOT/one/newfile.txt"
echo '[smoke] not in repo'
"$SELF_DIR/bin/bedit" -g "$TEST_ROOT/one/newfile.txt" >"$TMP_DIR/not_in_repo.out" 2>&1
rc=$?
cat "$TMP_DIR/not_in_repo.out"
[ "$rc" -ne 0 ] || fail "untracked local file unexpectedly succeeded"
assert_contains "$TMP_DIR/not_in_repo.out" "does not exist in the bedit repo"'''

if old not in s:
    raise SystemExit("expected-error smoke block not found")

s = s.replace(old, new, 1)
p.write_text(s)
PY

chmod +x smoke_test.sh

echo "[patched] expected-error smoke tests now accept non-zero exit status"
echo "[next] ./smoke_test.sh > trace.txt 2>&1"
