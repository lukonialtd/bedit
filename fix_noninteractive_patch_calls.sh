#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.patchflags.$TS"

python3 - <<'PY'
from pathlib import Path
p = Path("bin/bedit")
s = p.read_text()

s = s.replace(
    "system('patch','-s','-o',$out,$base,$diff_path) == 0 or die \"cannot apply diff\\n\";",
    "system('patch','-s','-N','-o',$out,$base,$diff_path) == 0 or die \"cannot apply diff\\n\";"
)

s = s.replace(
    "system('patch','-s','-o',$patched,$f,$dp) == 0 or die \"cannot apply diff\\n\";",
    "system('patch','-s','-N','-o',$patched,$f,$dp) == 0 or die \"cannot apply diff\\n\";"
)

s = s.replace(
    "system('patch','-s','-o',$rendered,$bp,$dp) == 0 or die \"cannot apply diff\\n\";",
    "system('patch','-s','-N','-o',$rendered,$bp,$dp) == 0 or die \"cannot apply diff\\n\";"
)

s = s.replace(
    "system('patch','-s','-o',$tmp_left,$bp1,$dp1) == 0",
    "system('patch','-s','-N','-o',$tmp_left,$bp1,$dp1) == 0"
)

s = s.replace(
    "system('patch','-s','-o',$tmp_right,$bp2,$dp2) == 0",
    "system('patch','-s','-N','-o',$tmp_right,$bp2,$dp2) == 0"
)

s = s.replace(
    "system('patch','-s','-o',$tmp_render,$bp,$dp) == 0",
    "system('patch','-s','-N','-o',$tmp_render,$bp,$dp) == 0"
)

p.write_text(s)
PY

chmod +x bin/bedit
echo "[patched] patch calls made non-interactive"
