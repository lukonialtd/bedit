#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)

for f in bin/bed bin/bvi bin/bnano bin/bemacs bin/bpico; do
  [ -f "$f" ] || continue

  cp -p "$f" "$f.envfix2.$TS"

  # FIX: do NOT inject perl into perl script
  # just export before execution

  tmp="$f.tmp"

  {
    echo '#!/usr/bin/env bash'
    echo 'export BEDIT_HOME="${BEDIT_HOME:-$HOME/bedit}"'
    echo 'exec perl "$0.perl" "$@"'
  } > "$tmp"

  mv "$f" "$f.perl"
  mv "$tmp" "$f"
  chmod +x "$f" "$f.perl"

  echo "[wrapped] $f"
done

echo "[done]"
