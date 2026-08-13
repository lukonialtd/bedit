#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

for f in bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs; do
  [ -f "$f" ] && cp -p "$f" "$f.nocolor.$TS"
done

python3 - <<'PY'
from pathlib import Path

files = ["bin/bed","bin/bvi","bin/bnano","bin/bpico","bin/bemacs"]

for fn in files:
    p = Path(fn)
    if not p.exists():
        continue

    s = p.read_text()

    # replace any use of color() with raw output
    s = s.replace("color($line)", "$line")
    s = s.replace("color($_)", "$_")

    p.write_text(s)
PY

chmod +x bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs
echo "[patched] removed color() calls from watcher"
