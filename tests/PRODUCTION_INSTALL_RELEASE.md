# Production installation and release packaging

`install_bedit.sh` is the single installer for extracted binary releases and
source builds. It validates all eight Rust binaries, including `bedit-ide`, before publishing a
versioned support payload and switching the `current` symlink. User/named/root
are unattended defaults; system installs use `/usr/local` and an isolated
`DESTDIR` seam in tests.

Transparent mode retains every named Bedit command and adds only those ordinary
editor-name shims whose underlying editors are resolved outside the install
command directory at invocation time. Shims export the invoked alias to the shared wrapper,
preventing PATH recursion. Mode changes and uninstall remove only marked Bedit
shims and restore any pre-existing command backup. History is never removed;
machine config is preserved unless `--purge-config` is explicitly requested.

`tests/production_install_release.sh` covers interactive and unattended scope,
named/transparent modes, user/system layouts, spaces, full-payload preflight,
idempotent upgrades, editor discovery, PATH acceptance/decline and startup-file
backup, config preservation, uninstall, all artifact names, deterministic
archives, SHA256SUMS, and installation from an extracted release with a failing
`cargo` shim on PATH.

`tests/production_temp_prefix.sh` installs real debug binaries into a temporary
prefix, launches the installed TUI in a bounded PTY, protects files through
installed vi and Neovim routes, uninstalls, verifies the original vi is exposed,
and checks for stale installed processes. Neither suite modifies the actual
home, `/usr/local`, `/etc/bedit`, or system editor commands.
