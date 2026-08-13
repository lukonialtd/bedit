# Stage 6 wrapper compatibility coverage

`tests/stage6_parity.sh` uses deterministic fake editors and installed real
editors to cover the shared Rust wrapper contract: command mapping, unchanged
argv, inherited stdin/stdout/stderr, exit and signal status, final flush,
repeated/stable saves, new and multiple files, exclusions, symlinks,
backup-only fallback, process cleanup, terminal restoration, and TTY-only UI.

The command matrix now includes `bnvim -> nvim`. Real editor boundaries remain
bounded and repository rendering is verified through the Rust CLI.
