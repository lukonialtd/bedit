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
requires a stable `save_id`, so retrying a publication under a new transport
request ID cannot create another revision. The process retains 4,096 entries
of each kind.

`hello` offers `versions: [1]` and must precede all other methods. Methods are:

- `capabilities`, `health`
- `track_existing {path}` and `track_new {path}`
- `successful_save {path, save_id}`
- `rename {old_path, new_path}` and `forget {path}`
- `history {path}`, `revision_read {path, revision}`
- `restore {path, revision}`

Paths are absolute local filesystem paths. Actor identity is never accepted
from requests; Bedit resolves it from the process environment and records the
integration name only as the editor. Revision content is returned as base64.

Session state records only the pre-save bytes needed to call the existing
mutation engine. Open, dirty changes, no-op saves, rename, forget/close, and
delete publish nothing. A changed successful save publishes once and advances
the baseline only after publication succeeds. `track_new` is accepted only
while the destination does not exist and establishes an empty preimage.
Overwrite Save As is unsupported in v1 unless a client captured and registered
the destination before overwrite; the v1 capabilities response therefore says
`save_as_overwrite: false`. Remote files, privileged editing, virtual files,
native Windows, and web clients are unsupported and fail closed at the client.
