# Stage 7 routing history

Stage 7 originally cut the default commands over to Rust. Stage 8E retired the
temporary migration fallback, so `tests/stage7_cutover.sh` now preserves the
still-relevant routing contract using Rust-only fixtures: every repository-local
and installed command resolves to its Rust binary, installation is idempotent,
and the obsolete implementation selector is rejected.

This document records an earlier migration stage; it is not a rollback guide.
