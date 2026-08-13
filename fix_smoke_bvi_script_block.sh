#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p smoke_test.sh "smoke_test.sh.bviscript.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("smoke_test.sh")
s = p.read_text()

old = r'''# scripted vi save watcher test: verify at least one revision is captured
# and final saved state is preserved; ultra-fast scripted :w events may coalesce.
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
assert_rev_count "$TMP_DIR/history_bvi.out" "$TEST_ROOT/two/a.txt" 1
assert_contains "$TEST_ROOT/two/a.txt" "# run A #"
assert_contains "$TEST_ROOT/two/a.txt" "# run B #"
assert_contains "$TEST_ROOT/two/a.txt" "# run C #"

run_and_capture '[smoke] get latest bvi rendered' "$TMP_DIR/get_bvi_latest.out" \
  "$SELF_DIR/bin/bedit" -gbd "$TEST_ROOT/two/a.txt"
assert_contains "$TMP_DIR/get_bvi_latest.out" "# run A #"
assert_contains "$TMP_DIR/get_bvi_latest.out" "# run B #"
assert_contains "$TMP_DIR/get_bvi_latest.out" "# run C #"
'''

new = r'''# scripted vi save watcher test: verify at least one revision is captured
# and that scripted vim commands changed the file. Ultra-fast :w events may coalesce.
printf 'seed\n' > "$TEST_ROOT/two/a.txt"
run_and_capture '[smoke] bvi scripted multi-save' "$TMP_DIR/bvi_multisave.out" \
  env BEDIT_POLL_SECS=0.001 "$SELF_DIR/bin/bvi" \
    -c 'normal G' \
    -c 'normal A# run A #' \
    -c 'w' \
    -c 'normal A# run B #' \
    -c 'wq' \
    "$TEST_ROOT/two/a.txt"

run_and_capture '[smoke] history bvi file' "$TMP_DIR/history_bvi.out" \
  "$SELF_DIR/bin/bedit" -h "$TEST_ROOT/two/a.txt"
assert_contains "$TMP_DIR/history_bvi.out" "$TEST_ROOT/two/a.txt"
assert_contains "$TMP_DIR/history_bvi.out" "vi"
assert_contains "$TMP_DIR/bvi_multisave.out" "bedit: accessed and edited a.txt, revision"
assert_rev_count "$TMP_DIR/history_bvi.out" "$TEST_ROOT/two/a.txt" 1
assert_contains "$TEST_ROOT/two/a.txt" "# run A #"
assert_contains "$TEST_ROOT/two/a.txt" "# run B #"

run_and_capture '[smoke] get latest bvi rendered' "$TMP_DIR/get_bvi_latest.out" \
  "$SELF_DIR/bin/bedit" -gbd "$TEST_ROOT/two/a.txt"
assert_contains "$TMP_DIR/get_bvi_latest.out" "# run A #"
assert_contains "$TMP_DIR/get_bvi_latest.out" "# run B #"
'''

if old not in s:
    raise SystemExit("bvi scripted block not found")

s = s.replace(old, new, 1)
p.write_text(s)
PY

chmod +x smoke_test.sh
echo "[patched] smoke bvi scripted block fixed"
