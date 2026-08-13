# Stage 5 mutation compatibility coverage

`tests/stage5_parity.sh` exercises the Rust CLI against deterministic
legacy-format repositories. It covers tagging, retagging, restore modes, goto,
missing and malformed inputs, write failures, corrupt diffs, strict local-first
resolution, defensive drift capture, backup-only fallback, and fail-closed
publication behavior.

Historical fixture labels used for output normalization do not invoke another
implementation. Repository-format compatibility is also covered by Rust
integration tests in `tests/legacy_store.rs`.
