#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.historysort.$TS"

python3 - <<'PY'
from pathlib import Path
import re

p = Path("bin/bedit")
s = p.read_text()

# primary block
s = re.sub(
r'@primary = sort \{.*?\} @primary;',
'''@primary = sort {
  $b->{epoch} <=> $a->{epoch} ||
  $b->{rev}   <=> $a->{rev}
} @primary;''',
s,
flags=re.S
)

# other block
s = re.sub(
r'@other = sort \{.*?\} @other;',
'''@other = sort {
  $b->{epoch} <=> $a->{epoch} ||
  $a->{path}  cmp $b->{path}  ||
  $b->{rev}   <=> $a->{rev}
} @other;''',
s,
flags=re.S
)

p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] history sorted by WHEN desc"
