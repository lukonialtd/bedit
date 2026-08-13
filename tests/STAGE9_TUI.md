# Stage 9 terminal UI

Bare `bedit` on an interactive stdin/stdout launches the Rust ratatui/crossterm
UI. Any explicit argument continues through the established CLI, while bare
non-TTY use prints ordinary usage with no terminal escape sequences.

The main screen follows Bedit's `WHERE / WHEN / WHAT CHANGED` model: repository
files on the left, the selected file's newest-first revision timeline at upper
right, and a colorized revision comparison below. Narrow terminals show a resize
message instead of panicking. The UI is keyboard-first and designed for ordinary
SSH terminals; v1 has no mouse support.

Keys: arrows or `h/j/k/l` navigate, Enter inspects rendered revision content,
`d` marks comparison revisions, `c` compares the mark to current, `/` searches
rendered history, `H` shows global recent activity, `t` tags, `g` restores the
rendered historical state, `r` restores the historical backup, `e` opens the
file through the shared protected `bvi` wrapper, `?` shows help, Esc cancels or
returns, and `q` quits.

Tag and restore actions call Rust mutation/store APIs directly. Restore/goto use
the existing defensive preservation and revision-publication service. Opening an
editor leaves raw/alternate-screen mode first, uses the shared wrapper/session,
then restores the TUI and refreshes repository state. A drop guard restores raw
mode, cursor visibility, and the normal screen on ordinary errors and unwinding.
The application/navigation state contains no terminal handles and is unit-tested
independently; a bounded PTY test covers real startup, quit, CLI routing, and
terminal cleanup.
