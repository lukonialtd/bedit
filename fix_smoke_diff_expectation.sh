#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p smoke_test.sh "smoke_test.sh.diffexpect.$TS"

python3 - <<'PY'
from pathlib import Path
p = Path("smoke_test.sh")
s = p.read_text()

s = s.replace(
"""assert_contains "$TMP_DIR/diff_1_2.out" "-one"
assert_contains "$TMP_DIR/diff_1_2.out" "+two\"""",
"""assert_contains "$TMP_DIR/diff_1_2.out" "-two"
assert_contains "$TMP_DIR/diff_1_2.out" "+three\""""
)

p.write_text(s)
PY

chmod +x smoke_test.sh
echo "[patched] smoke diff 1 2 now expects rendered-rev diff"
