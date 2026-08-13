#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p smoke_test.sh "smoke_test.sh.livelabel.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("smoke_test.sh")
s = p.read_text()

old = '''assert_contains "$TMP_DIR/diff_2_live.out" "@live"
assert_contains "$TMP_DIR/diff_2_live.out" "+local drift"'''

new = '''assert_contains "$TMP_DIR/diff_2_live.out" "@2"
assert_contains "$TMP_DIR/diff_2_live.out" "$TEST_ROOT/one/a.txt"
assert_contains "$TMP_DIR/diff_2_live.out" "+local drift"'''

if old not in s:
    raise SystemExit("diff rev 2 vs live assertion block not found")

s = s.replace(old, new, 1)
p.write_text(s)
PY

chmod +x smoke_test.sh
echo "[patched] smoke live-diff label expectation fixed"
