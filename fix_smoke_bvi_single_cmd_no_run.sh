#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p smoke_test.sh "smoke_test.sh.bvicmd.$TS"

python3 - <<'PY'
from pathlib import Path

p = Path("smoke_test.sh")
s = p.read_text()

old = """-c 'normal G' \\
    -c 'normal A# run 01 #' -c 'w' \\
    -c 'normal A# run 02 #' -c 'w' \\
    -c 'normal A# run 03 #' -c 'w' \\
    -c 'normal A# run 04 #' -c 'w' \\
    -c 'normal A# run 05 #' -c 'w' \\
    -c 'normal A# run 06 #' -c 'w' \\
    -c 'normal A# run 07 #' -c 'w' \\
    -c 'normal A# run 08 #' -c 'w' \\
    -c 'normal A# run 09 #' -c 'w' \\
    -c 'normal A# run 10 #' -c 'wq' \\"""

new = """-c 'normal G | \\
normal A# run 01 # | w | \\
normal A# run 02 # | w | \\
normal A# run 03 # | w | \\
normal A# run 04 # | w | \\
normal A# run 05 # | w | \\
normal A# run 06 # | w | \\
normal A# run 07 # | w | \\
normal A# run 08 # | w | \\
normal A# run 09 # | w | \\
normal A# run 10 # | wq' \\"""

if old not in s:
    raise SystemExit("bvi command block not found")

s = s.replace(old, new, 1)
p.write_text(s)
PY

chmod +x smoke_test.sh
echo "[patched] bvi scripted test now uses single -c command chain"
echo "[next] run manually: ./smoke_test.sh > trace.txt 2>&1"
