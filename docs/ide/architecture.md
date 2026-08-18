# IDE architecture (IDE-0 / IDE-1 review point)

## Chosen boundary

The common boundary is the long-lived local `bedit-ide` subprocess described in
[`protocol/ide-v1.md`](../../protocol/ide-v1.md). It uses newline-delimited JSON
over stdio and directly calls the existing Rust `Store`, `create_revision`, and
`restore_revision` APIs. The process owns only ephemeral tracking and
idempotency state. The existing Bedit engine remains the sole repository
writer and resolves runtime actor identity itself.

This is smaller than a daemon or local socket, avoids lifecycle/authentication
work for an ambient service, and works for future JVM and native clients. A
one-shot machine-readable CLI cannot retain pre-save baselines or save-ID
idempotency across saves. Local IPC adds no capability needed by IDE-1. Turning
all mutation code into a separately versioned Rust crate would be speculative;
the current public Rust module seam is already sufficient inside this process.

The protocol process must run on the user's local machine and uses the user's
normal locally accessible Bedit repository (normally `$HOME/bedit`). It never
creates or copies a repository on a remote host.

## Security and compatibility

- Absolute local regular-file paths only; non-file URIs fail closed in VS Code.
- No actor, repository location, privilege, or sudo policy is accepted from a
  protocol request.
- Repository format, allocation, locks, trusted-FD publication, mirror policy,
  diff fallback, and restore rollback remain in existing code.
- Workspace trust is required before spawning a configured executable. The
  executable setting is machine-scoped and listed as restricted in untrusted
  workspaces.
- Remote extension hosts, web, virtual workspaces, native Windows, and
  privileged/root editing are unsupported.
- The extension contains no Bedit repository-path or repository-write logic.

The IDE binary is currently a development artifact (`cargo build --bin
bedit-ide`). Adding it to production archives/installers is deliberately left
for release integration after IDE-1 review; existing release infrastructure was
not changed in this branch.

## Save state machine

`track_existing` reads the open baseline without publication. Dirty events are
UI state only. `onDidSaveTextDocument` sends `successful_save`, which rereads
the local file and publishes exactly when bytes differ. A successful publish
advances the baseline; a failed publish does not. Autosave and Save All use the
same event and therefore the same operation. Close/delete call `forget` and
publish nothing. Rename moves an unchanged baseline and rejects changed
destination bytes.

New-file safety requires `onWillCreateFiles` to register `track_new` while the
destination is absent. `onDidCreateFiles` is too late and is observational
only. The Extension Development Host acceptance proves this path for a file
created through `WorkspaceEdit.createFile`, followed by its first save.

Interactive untitled Save As and overwrite Save As do not expose a proven
destination-preimage lifecycle in the current acceptance harness. An untitled
save is allowed only when the destination was already registered by the
pre-create event; otherwise the client warns and publishes nothing. Full Save
As protection is not claimed.

## Remote bridge status

VS Code remote workspaces split a local UI extension host from remote file
storage. Spawning Bedit remotely would violate the local-history rule. A future
bridge must keep `bedit-ide` and history local while a VS Code-side file channel
captures remote preimages and successful-save bytes. That also requires a
carefully specified stable remote resource identity because the existing engine
records and restores local paths. Protocol v1 intentionally does not invent
that identity, stream remote bytes into local history, copy history remotely,
or claim remote restore semantics.
