# VS Code MVP development and acceptance

The extension is under `integrations/vscode`. It is a desktop Node extension
that prefers the local UI extension host and supports local normal-user macOS
and Linux only.

Build and run the focused tests:

```sh
cargo build --locked --bin bedit-ide
cd integrations/vscode
npm ci --ignore-scripts
npm test
xvfb-run -a npm run test:integration # Linux headless host
```

For manual Extension Development Host use, build `bedit-ide`, put
`target/debug` on `PATH` (or set the machine-scoped `bedit.integrationPath` to
the absolute binary), open `integrations/vscode` in VS Code, and press F5.

Production packaging uses `npm run package:vsix` and writes
`dist/bedit-vscode-0.1.1.vsix`. The package contains only the manifest,
README/license notice, and five compiled production modules. At runtime the
extension resolves a local executable in this order: validated absolute
user/global override, `$HOME/.local/bin/bedit-ide`, `/usr/local/bin/bedit-ide`,
then executable regular files found through absolute local PATH entries.
Workspace overrides are ignored.

The status bar has four states: protected, pending, unavailable, and
unsupported. Changed documents show pending; successful changed or no-op saves
return to protected. Only unavailable protection and untracked save destinations
show warnings. Commands are `Bedit: Show Status` and `Bedit: Restart
Integration`.

## Lifecycle evidence

The real Extension Development Host test on VS Code 1.133.0 observed the
following public API behavior:

| Workflow | Boundary/result |
| --- | --- |
| Open existing | `onDidOpenTextDocument`; baseline only |
| Dirty edit | `onDidChangeTextDocument`; no protocol save |
| Explicit save/no-op/repeated | synchronous persisted-byte capture in `onDidSaveTextDocument`; exact revision counts |
| New local file | `onWillCreateFiles` before creation allowed empty-preimage registration |
| Save All | independent `onDidSaveTextDocument` publications |
| Untitled -> new file | pre-create, destination open, will-save, did-save |
| Existing -> new destination | pre-create, destination open, will-save, did-save |
| Existing -> overwrite | no create event; destination opens with its preimage before will-save/did-save |
| Already-open/stale overwrite | will-save captures the immediate destination bytes; exact backup asserted |
| Repeated overwrite | each overwrite preserves its new immediate destination preimage |
| Untitled -> existing overwrite | prepared immediate preimage and exactly one revision |
| Cancelled Save As | no will-save/did-save and no publication |
| Destination changed during preparation | VS Code rejects the write; Bedit publishes nothing |
| Rename | `onDidRenameFiles`; bookkeeping only |
| Delete | `onDidDeleteFiles`; forget only |
| Close | `onDidCloseTextDocument`; forget only |

Unit contract tests additionally cover autosave equivalence, cancelled/failed
save absence, non-file URIs, untrusted/remote/web hosts, process failure,
restart, multi-file behavior, discovery/security failures, deterministic lifecycle barriers, and the rule
that production extension sources never write the Bedit repository. Protocol
v1 now also has backward-compatible bounded newest-first history pages, opaque
rendered revision reads, and durable restore operation identity. Restore retry
reuses durable drift/restore publication identities and returns a deterministic
conflict for an unrecognized live state. A non-cooperating external writer in
the narrow existing filesystem replacement interval remains outside the
supported normal-user IDE model. Actual
timed autosave, macOS Extension Development Host execution, and remote hosts
remain unverified at this review point and are not claimed. Deterministic real
process tests cover kills before publication and after publication before
acknowledgement.

Official API rationale follows the VS Code documentation for
[workspace trust](https://code.visualstudio.com/api/extension-guides/workspace-trust),
[virtual workspaces](https://code.visualstudio.com/api/extension-guides/virtual-workspaces),
and [remote extension hosts](https://code.visualstudio.com/api/advanced-topics/remote-extensions).
