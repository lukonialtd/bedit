#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.dimrows.$TS"

python3 - <<'PY'
from pathlib import Path
p = Path("bin/bedit")
s = p.read_text()

old = """sub paint_sync {
  my ($text,$path,$rev)=@_;
  return $text unless color_enabled();

  if (!is_latest_rev($path,$rev)) {
    return "\\e[37m$text\\e[0m";
  }

  return is_in_sync($path,$rev)
    ? "\\e[32m$text\\e[0m"
    : "\\e[31m$text\\e[0m";
}"""

new = """sub paint_sync {
  my ($text,$path,$rev)=@_;
  return $text unless color_enabled();

  if (!is_latest_rev($path,$rev)) {
    return "\\e[2m$text\\e[0m";  # dim instead of white
  }

  return is_in_sync($path,$rev)
    ? "\\e[32m$text\\e[0m"
    : "\\e[31m$text\\e[0m";
}"""

if old not in s:
    raise SystemExit("paint_sync block not found")

s = s.replace(old, new, 1)
p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] non-latest rows now dimmed"
