#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

for f in bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs; do
  [ -f "$f" ] && cp -p "$f" "$f.poll20ms.$TS"
done

python3 - <<'PY'
from pathlib import Path

files = ["bin/bed","bin/bvi","bin/bnano","bin/bpico","bin/bemacs"]

for fn in files:
    p = Path(fn)
    if not p.exists():
        continue

    s = p.read_text()

    s = s.replace(
"""    select(undef, undef, undef, 0.10);""",
"""    select(undef, undef, undef, 0.02);"""
    )

    s = s.replace(
"""    select(undef, undef, undef, 0.25);""",
"""    select(undef, undef, undef, 0.02);"""
    )

    p.write_text(s)
PY

chmod +x bin/bed bin/bvi bin/bnano bin/bpico bin/bemacs
echo "[patched] save watcher polling now 20ms"
