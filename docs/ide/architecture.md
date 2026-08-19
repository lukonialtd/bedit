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

`track_existing` receives an immutable open-time baseline without publication.
Dirty events are UI state only. `onDidSaveTextDocument` synchronously captures
persisted bytes and sends them with `successful_save`. The agent publishes only
those supplied bytes. A successful publish advances the baseline; a failed
publish does not. Per-path queues order open, save, rename, and close while
unrelated files proceed independently. Autosave and Save All use the same event.
Close/delete call `forget` and publish nothing.

`onWillSaveTextDocument` synchronously captures the immediate filesystem
preimage and sends `prepare_save`. The agent keeps it separate from the
committed baseline until publication succeeds. This refreshes already-open or
externally changed Save As destinations; missing preparation fails closed.
Pending immutable preimages, saved bytes, and save IDs remain in extension
memory across integration-process replacement and are retried after retracking.

Changed saves reserve an opaque identity and revision number in the additive
trusted `ide-publications` child while holding the existing publication lock.
The durable `reserved -> publishing -> committed` state is atomically replaced,
and its fingerprint binds both immutable preimage and saved bytes. Restart
recovery proves every required revision artifact and index link; it returns the
complete revision or removes partial artifacts from only that reserved slot and
republishes the same number. Existing access, backup, diff, tag, actor, and
directory records remain unchanged.

For concurrency with pre-IDE binaries, reservation first publishes a valid
legacy access allocation guard under the same lock. Baseline allocators count
that revision number without understanding `ide-publications`. The marker is
recoverable if the IDE dies before writing its sidecar, and is replaced with
final access metadata before diff/actor/backup artifacts become visible. IDE
publication orders diff and any actor sidecar before backup, so legacy
discovery cannot observe incomplete represented content.

The controller records each successful-save event in its pending replay set
before the per-path queue can be invalidated. Integration replacement therefore
replays every captured save in order, including saves queued behind an unknown-
outcome publication.

## IDE identity storage and actor scope

Identity entries are permanent in IDE-1; deletion without a durable retention
contract would reintroduce duplicate replay. Measured JSON record sizes were
approximately 3.2 KiB for a 1 KiB document, 175 KiB for 64 KiB, and 700 KiB for
256 KiB because the identity binds both pre-save and saved bytes. At the 64 KiB
measurement this projects to roughly 175 MB / 17.5 GB / 175 GB for 1,000 /
100,000 / 1,000,000 saves. Initial normal-user IDE usage is expected to remain
well below the high-volume cases, but digest-backed compaction/retention is an
explicit future operational item; IDE-1 performs no unsafe cleanup.

Supported IDE publication is normal-user only, where runtime actor and history
owner are the same and no actor sidecar is created. The crash matrix therefore
does not include `after-actor`. The recovery proof still validates and orders
an actor sidecar if the shared mutation layer supplies one, without claiming or
enabling privileged IDE support.

New-file safety requires `onWillCreateFiles` to register `track_new` while the
destination is absent. `onDidCreateFiles` is too late and is observational
only. The Extension Development Host acceptance proves this path for a file
created through `WorkspaceEdit.createFile`, followed by its first save.

VS Code 1.133 acceptance proves interactive untitled and existing-file Save As
to a new destination emit `onWillCreateFiles` before creation, followed by a
destination file open, will-save, and did-save. Overwrite Save As emits no
create event, but opens the destination file URI while its pre-overwrite bytes
are still readable, before will-save and did-save. The extension synchronously
captures that open event's bytes and supplies them to `track_existing`; the
will-save capture then proves the immediate preimage even when the destination
was already open. No `TextDocument` object-identity correlation is used.

## Remote bridge status

VS Code remote workspaces split a local UI extension host from remote file
storage. Spawning Bedit remotely would violate the local-history rule. A future
bridge must keep `bedit-ide` and history local while a VS Code-side file channel
captures remote preimages and successful-save bytes. That also requires a
carefully specified stable remote resource identity because the existing engine
records and restores local paths. Protocol v1 intentionally does not invent
that identity, stream remote bytes into local history, copy history remotely,
or claim remote restore semantics.
