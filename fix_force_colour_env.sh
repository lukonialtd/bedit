#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.forcecolour.$TS"

python3 - <<'PY'
from pathlib import Path
p = Path("bin/bedit")
s = p.read_text()

old = """sub color_enabled {
  return -t STDOUT ? 1 : 0;
}
"""
new = """sub color_enabled {
  return 1 if defined $ENV{BEDIT_COLOR} && $ENV{BEDIT_COLOR} =~ /^(1|yes|true)$/i;
  return -t STDOUT ? 1 : 0;
}
"""
if old not in s:
    raise SystemExit("color_enabled block not found")

s = s.replace(old, new, 1)
p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] BEDIT_COLOR env override added"
