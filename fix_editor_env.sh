#!/usr/bin/env bash

TS=$(date +%Y%m%d-%H%M%S)
cp -p bin/bedit "bin/bedit.editorfix.$TS"

sed -i 's/system(\$EDITOR,@all)/local \$ENV{BEDIT_HOME}=\$ROOT; system(\$EDITOR,@all)/' bin/bedit

chmod +x bin/bedit

echo "[patched] editor env fixed"
