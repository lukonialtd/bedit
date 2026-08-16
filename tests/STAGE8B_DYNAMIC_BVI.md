# Stage 8B Linux dynamic bvi discovery

Stage 8B extends only the Linux Rust `bvi` wrapper. While Vim is alive, the
existing editor-session loop periodically reads `/proc/<vim-pid>/fd`. Linux also
retains inotify open/create/move events in the working and tracked-file
directories so a small file whose descriptor closes between samples can still
be baselined before an ordinary human edit. Both sources use the same canonical
candidate filter and save-watcher target collection. The child PID used for
signal forwarding is the same PID used for discovery; there is no second worker
or PID lifecycle.

Discovery defaults to a 5 ms cadence and can be adjusted for deterministic tests
with `BEDIT_DISCOVERY_SECS`. The session still uses the existing stable-save
polling and final flush. An accepted descriptor establishes only a baseline; it
does not itself publish a revision. Repeated descriptor sightings are
canonical-path deduplicated.

Candidates must be absolute, existing regular files. The filter rejects deleted
descriptors, inherited standard descriptors 0/1/2, special files, directories,
`/proc`, `/sys`, `/dev`, `/run`, every
configured Bedit repository area, configured exclusions, already tracked files,
Vim swap/temp/backup names, known Vim runtime/config filenames, all dynamically
opened `.vim` assets, standard and configured Vim runtime roots, and user Vim
configuration/plugin roots. This intentionally favors false negatives over
backing up arbitrary files Vim opens internally. Explicit `.vim` targets retain
the accepted explicit-target behavior because they enter the watcher before
dynamic filtering.

`tests/stage8b_dynamic_bvi.sh` exercises real Vim opening `b.txt` from an
`a.txt` session, verifies its pre-edit baseline and exactly one saved revision,
checks Rust rendering, ensures no unrelated/runtime/temp records, and
covers discovery-without-save, discovered new-file final flush, transient process
exit during observation, and the non-bvi scope boundary. `/proc` read failures
are ignored and retried on the next cadence; they never stop explicit tracking
and produce no warning flood.

This stage adds no discovery to bed, Nano, Pico, or Emacs; no macOS/lsof path; no
TUI; and no repository-format change. Observation remains bounded and best
effort outside watched directories. It is non-recursive, session-scoped, and
targets human-paced editing; it does not monitor the entire filesystem.
