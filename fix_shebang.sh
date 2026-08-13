#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.shebangfix.bak.$TS"

# Ensure perl shebang at top
sed -i '1s|^|#!/usr/bin/env perl\n|' bin/bedit

chmod +x bin/bedit

echo "[fixed] shebang restored"
head -5 bin/bedit
