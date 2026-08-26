#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VSCODE="$ROOT/integrations/vscode"
VSIX="$VSCODE/dist/bedit-vscode-0.1.1.vsix"
fail() { echo "[vscode-package][FAIL] $*" >&2; exit 1; }

(cd "$VSCODE" && npm run package:vsix >/dev/null)
[ -f "$VSIX" ] || fail 'VSIX was not produced'
listing=$(unzip -Z1 "$VSIX")
for path in extension/package.json extension/readme.md extension/LICENSE.txt \
  extension/dist-out/controller.js extension/dist-out/discovery.js \
  extension/dist-out/extension.js extension/dist-out/history.js \
  extension/dist-out/historyModel.js extension/dist-out/protocol.js \
  extension.vsixmanifest '[Content_Types].xml'; do
  printf '%s\n' "$listing" | grep -Fx "$path" >/dev/null || fail "missing $path"
done
if printf '%s\n' "$listing" | grep -E 'node_modules|/test/|\.map$|Bedit_Prompt|target/|\.git|/repo/' >/dev/null; then
  fail 'VSIX contains a forbidden development or repository file'
fi
[ "$(printf '%s\n' "$listing" | wc -l | tr -d ' ')" -eq 11 ] || fail 'VSIX allowlist changed unexpectedly'
unzip -p "$VSIX" extension/package.json | node -e '
  let text=""; process.stdin.on("data", chunk => text += chunk); process.stdin.on("end", () => {
    const p=JSON.parse(text); if(p.version!=="0.1.1" || p.main!=="./dist-out/extension.js") process.exit(1);
    if(p.capabilities?.virtualWorkspaces?.supported!==false) process.exit(1);
    if(p.contributes?.configuration?.properties?.["bedit.integrationPath"]?.scope!=="machine") process.exit(1);
  });' || fail 'packaged manifest contract failed'
echo "[vscode-package] $(basename "$VSIX") contents verified"
