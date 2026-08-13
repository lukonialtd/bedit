# Stage 4 read-only compatibility coverage

`tests/stage4_parity.sh` builds deterministic legacy-format fixtures and exercises
the Rust CLI across help, history, get modes, rendered backup-only revisions,
where, search, diff, listing modes, aliases, malformed inputs, exit codes,
redirected colour, forced colour, and TTY colour.

The historical two-pass fixture labels remain to detect nondeterminism, but both
passes execute Rust. No live legacy implementation is required.
