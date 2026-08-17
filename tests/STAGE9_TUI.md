# Stage 9 terminal UI

Bare `bedit` on an interactive stdin/stdout launches the Rust ratatui/crossterm
UI. Any explicit argument continues through the established CLI, while bare
non-TTY use prints ordinary usage with no terminal escape sequences.

The shared page has a fixed animated BEDIT header, a
`Timeline / Repos/Files / Search` tab row, tab-specific content, and a persistent
colorized Diff panel. Timeline is the default. Repos/Files retains the repository
tree and selected-file history layout. Narrow terminals simplify the header and
metadata before falling back to a resize message. The UI is keyboard-first and
designed for ordinary SSH terminals; v1 has no mouse support.

Keys: Tab/Shift-Tab switch tabs, arrows or `h/j/k/l` navigate, Enter inspects
rendered revision content,
`d` marks comparison revisions, `c` compares the mark to current, `/` searches
rendered history, `H` returns to Timeline, `t` tags, `g` restores the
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
terminal cleanup. Header timing uses monotonic deadlines: the slogan accumulates
at two-second intervals, a 1.8-second rainbow follows, and only the rainbow
repeats after roughly 60 static seconds. Static periods do not poll at animation
frame rate.
