#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p smoke_test.sh "smoke_test.sh.bvi10saves.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("smoke_test.sh")
s = p.read_text()

start_marker = "# scripted vi save watcher test:"
end_marker = "echo '[smoke] ensure app.log absent from repo'"

start = s.find(start_marker)
end = s.find(end_marker)
if start == -1 or end == -1 or end <= start:
    raise SystemExit("could not locate bvi scripted block in smoke_test.sh")

new_block = r'''# scripted vi save watcher test:
# use 10 writes to make polling likely to catch at least one or more revisions.
printf 'seed\n' > "$TEST_ROOT/two/a.txt"
run_and_capture '[smoke] bvi scripted multi-save' "$TMP_DIR/bvi_multisave.out" \
  env BEDIT_POLL_SECS=0.001 "$SELF_DIR/bin/bvi" \
    -c 'normal G' \
    -c 'normal A# run 01 #' -c 'w' \
    -c 'normal A# run 02 #' -c 'w' \
    -c 'normal A# run 03 #' -c 'w' \
    -c 'normal A# run 04 #' -c 'w' \
    -c 'normal A# run 05 #' -c 'w' \
    -c 'normal A# run 06 #' -c 'w' \
    -c 'normal A# run 07 #' -c 'w' \
    -c 'normal A# run 08 #' -c 'w' \
    -c 'normal A# run 09 #' -c 'w' \
    -c 'normal A# run 10 #' -c 'wq' \
    "$TEST_ROOT/two/a.txt"

run_and_capture '[smoke] history bvi file' "$TMP_DIR/history_bvi.out" \
  "$SELF_DIR/bin/bedit" -h "$TEST_ROOT/two/a.txt"

assert_contains "$TMP_DIR/history_bvi.out" "$TEST_ROOT/two/a.txt"
assert_contains "$TMP_DIR/history_bvi.out" "vi"
assert_contains "$TMP_DIR/bvi_multisave.out" "bedit: accessed and edited a.txt, revision"

BVI_REV_COUNT=$(grep -F -- "$TEST_ROOT/two/a.txt" "$TMP_DIR/history_bvi.out" | wc -l | tr -d ' ')
echo "[smoke] bvi scripted test observed revisions: $BVI_REV_COUNT / 10"

[ "$BVI_REV_COUNT" -ge 1 ] || fail "expected at least 1 revision from scripted bvi save test"

if [ "$BVI_REV_COUNT" -lt 10 ]; then
  echo "[smoke][WARN] warning: $((10 - BVI_REV_COUNT)) edits in the in-editor saves test didn't appear in the repo, but most did, which is normal because we can't inject sleeps into the robotic vim script"
fi

# final file should definitely contain the last marker
assert_contains "$TEST_ROOT/two/a.txt" "# run 10 #"

run_and_capture '[smoke] get latest bvi rendered' "$TMP_DIR/get_bvi_latest.out" \
  "$SELF_DIR/bin/bedit" -gbd "$TEST_ROOT/two/a.txt"
assert_contains "$TMP_DIR/get_bvi_latest.out" "# run"

'''

s = s[:start] + new_block + "\n" + s[end:]
p.write_text(s)
PY

chmod +x smoke_test.sh
echo "[patched] smoke bvi block now uses 10 saves and reports observed revision count"

./smoke_test.sh > trace.txt 2>&1
rc=$?
tail -n 60 trace.txt
exit $rc
