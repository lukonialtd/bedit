#!/usr/bin/env bash
TS=$(date +%Y%m%d-%H%M%S)

cp smoke_test.sh "smoke_test.sh.bak.$TS"

cat > smoke_test.sh <<'SMOKEEOF'
#!/usr/bin/env bash

set -u

export PATH="$(pwd)/bin:$PATH"
export BEDIT_HOME="$(pwd)/.bedit-test"

rm -rf "$BEDIT_HOME"

echo "[smoke] using bedit: $(command -v bedit)"
echo "[smoke] start"

bedit -g testfile
bedit -h testfile
bedit -w testfile

echo "[smoke] complete"
SMOKEEOF

chmod +x smoke_test.sh

echo "==== type -a bedit ===="
type -a bedit || true
echo

echo "==== local bin/bedit first lines ===="
sed -n '1,40p' bin/bedit
echo

echo "==== rewritten smoke_test.sh ===="
sed -n '1,40p' smoke_test.sh
echo

echo "==== running smoke ===="
./smoke_test.sh
