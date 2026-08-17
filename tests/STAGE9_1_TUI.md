# Stage 9.1 TUI history/search/navigation

Bare interactive `bedit` presents Timeline, Repos/Files, and Search as persistent
tabs over one shared Diff context. Historical search uses rendered revisions and
existing metadata from the Rust store API, shows match context, and supports
path, tag, actor, editor, and date/time filters through the `f` overlay.

Timeline, inspection, and search views show meaningful UTC edit
times at the precision stored in access records, plus editor, actor, and prominent
tags where terminal width permits. File rows show explained same-day revision
counts. Wide, medium, minimum, and below-minimum layouts are tested; selection,
tree expansion, and pane/overlay viewport state persist for the TUI session.

Timeline derives CREATE, EDIT, and ACCESS events from existing records, newest
first. Access-only selections state that no content changed; `f` switches between
all events and changes. No repository-format event data is invented.

Diff navigation supports line and Page Up/Down scrolling, `n`/`N` hunk movement,
the existing `d`/`d` arbitrary comparison, and `c` marked-to-current comparison.
Inspection includes full metadata and numbered rendered content. Restore and goto
confirm that current state is preserved and that the chosen historical state is
published as a new revision through the existing defensive mutation API.

The legacy repository metadata does not contain an editor-session identifier.
Stage 9.1 therefore does not group revisions using an uncertain timing heuristic.
Truthful durable grouping is deferred until maintainers explicitly approve how a
session identity should be represented; no repository-format change is made here.

`tests/stage9_1_tui.sh` runs state tests and a bounded PTY flow through history,
two-point diff selection, hunk navigation, search, inspection, Timeline, help,
and clean quit. Editor-wrapper save reporting remains covered separately and is
silent while editors own their terminals.
