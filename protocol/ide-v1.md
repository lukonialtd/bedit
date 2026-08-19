# Bedit IDE Protocol v1

The IDE boundary is a long-lived local `bedit-ide` child process using one
newline-delimited JSON request and response per line on stdio. Stderr is
diagnostic only. This avoids a daemon, socket, remote repository, and duplicate
history implementation while reusing Bedit's existing mutation and restore
engine.

Every request contains `v: 1`, a non-empty idempotency `id`, `method`, and a
`params` object. Every response echoes `v` and `id`, has `ok`, and contains
exactly one of `result` or deterministic `error` (`code`, `message`,
`retryable`). Repeating an identical request ID returns the cached response;
reusing it for different content returns `id_conflict`. `successful_save` also
requires a stable opaque `save_id` of at most 128 UTF-8 bytes. Changed saves
reserve that identity durably under the existing repository publication lock,
so retrying after process restart cannot create another revision. The process
retains 4,096 request/save responses only as an optimization; correctness does
not depend on that evictable cache.

`hello` offers `versions: [1]` and a `client` identifier and must precede all
other methods. The client identifier matches `[a-z][a-z0-9-]{0,31}` and is
frozen for the session. It identifies only the editor implementation recorded
in revision metadata (for example `vscode`, `jetbrains`, or `xcode`); it cannot
select or influence trusted actor identity. Methods are:

- `capabilities`, `health`
- `track_existing {path, content: {encoding: "base64", data}}` and `track_new {path}`
- `prepare_save {path, content: {encoding: "base64", data}}`
- `successful_save {path, save_id, content: {encoding: "base64", data}}`
- `rename {old_path, new_path}` and `forget {path}`
- `history {path}`, `revision_read {path, revision}`
- `restore {path, revision}`

Paths are absolute local filesystem paths. Actor identity, sudo identity,
repository location, and privilege policy are never accepted from requests;
Bedit resolves them from the process environment. Revision content is returned
as base64.

Session state records only the pre-save bytes needed to call the existing
mutation engine. `track_existing` binds immutable client-captured open bytes;
the process never races a later pathname reread for that baseline. Open, dirty
changes, no-op saves, rename, forget/close, and delete publish nothing. A changed
successful save publishes the immutable bytes supplied for that event and
advances the baseline only after publication succeeds. `track_new` is accepted
only while the destination does not exist and establishes an empty preimage.
Overwrite Save As is supported only when a client captures and registers the
destination before overwrite; the v1 capabilities response says
`save_as_overwrite: true`. Remote files, privileged editing, virtual files,
native Windows, and web clients are unsupported and fail closed at the client.

`prepare_save` supplies the immediate filesystem preimage synchronously
captured at the editor will-save boundary. It neither publishes nor advances
the committed baseline; `successful_save` without a preparation fails closed.
Durable reservations use the additive trusted `ide-publications` repository
child. Existing revision discovery and four-field access records are unchanged.
A reservation fixes its revision number under the existing publication lock;
the durable record advances through `reserved`, `publishing`, and `committed`
using atomic trusted-file replacement. The fingerprint binds both prepared
preimage and post-save bytes. On every replay Bedit proves the access, backup,
optional diff/actor, branch, and index-link artifacts. Missing artifacts are a
recoverable partial transaction: Bedit removes only that reserved slot and
republishes it exactly once. Mismatched artifacts fail closed as corruption.

Before creating the sidecar, Bedit publishes a temporary valid access-record
allocation guard. Pre-IDE writers already count that number while allocating,
so they cannot collide with an in-progress IDE reservation and need no knowledge
of `ide-publications`. The guard is ignored by legacy history discovery until a
backup exists and is replaced by final access metadata before that point.
