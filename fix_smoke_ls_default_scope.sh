#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p smoke_test.sh "smoke_test.sh.lsscope.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("smoke_test.sh")
s = p.read_text()

s = s.replace(
'''run_and_capture '[smoke] ls default' "$TMP_DIR/ls_default.out" \\
  "$SELF_DIR/bin/bedit" -ls
assert_contains "$TMP_DIR/ls_default.out" "$TEST_ROOT/one/a.txt"''',
'''run_and_capture '[smoke] ls default' "$TMP_DIR/ls_default.out" \\
  "$SELF_DIR/bin/bedit" -ls "$TEST_ROOT/one"
assert_contains "$TMP_DIR/ls_default.out" "a.txt"'''
)

s = s.replace(
'''run_and_capture '[smoke] ls by file' "$TMP_DIR/ls_file.out" \\
  "$SELF_DIR/bin/bedit" -lsf
assert_contains "$TMP_DIR/ls_file.out" "$TEST_ROOT/one/a.txt"''',
'''run_and_capture '[smoke] ls by file' "$TMP_DIR/ls_file.out" \\
  "$SELF_DIR/bin/bedit" -lsf "$TEST_ROOT/one"
assert_contains "$TMP_DIR/ls_file.out" "a.txt"'''
)

s = s.replace(
'''run_and_capture '[smoke] ls by user' "$TMP_DIR/ls_user.out" \\
  "$SELF_DIR/bin/bedit" -lsu
assert_contains "$TMP_DIR/ls_user.out" "root"''',
'''run_and_capture '[smoke] ls by user' "$TMP_DIR/ls_user.out" \\
  "$SELF_DIR/bin/bedit" -lsu "$TEST_ROOT/one"
assert_contains "$TMP_DIR/ls_user.out" "root"'''
)

s = s.replace(
'''run_and_capture '[smoke] ls grouped' "$TMP_DIR/ls_group.out" \\
  "$SELF_DIR/bin/bedit" -lsg
assert_contains "$TMP_DIR/ls_group.out" "FILE:"
assert_contains "$TMP_DIR/ls_group.out" "$TEST_ROOT/one/a.txt"''',
'''run_and_capture '[smoke] ls grouped' "$TMP_DIR/ls_group.out" \\
  "$SELF_DIR/bin/bedit" -lsg "$TEST_ROOT/one"
assert_contains "$TMP_DIR/ls_group.out" "FILE:"
assert_contains "$TMP_DIR/ls_group.out" "a.txt"'''
)

p.write_text(s)
PY

chmod +x smoke_test.sh
echo "[patched] smoke ls expectations updated for directory-scoped -ls"

./smoke_test.sh > trace.txt 2>&1
rc=$?
tail -n 80 trace.txt
exit "$rc"
