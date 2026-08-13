Bedit — Rust revision-backed editing

Bedit is implemented in Rust. The active command set is:

  bedit  repository CLI
  bed    ed wrapper
  bvi    vi wrapper
  bnvim  Neovim wrapper
  bnano  Nano wrapper
  bpico  Pico wrapper
  bemacs Emacs wrapper

Run bare `bedit` in a terminal for the interactive repository/history/diff UI.
Existing options such as `bedit -h`, `-s`, `-d`, `-tag`, and `-goto` remain
available unchanged for scripts and direct use. Press `?` in the UI for keys.

Install system-wide with:

  sudo ./install_bedit.sh --prefix /usr/local

The installer asks where sudo-initiated edits should store history. Enter (or
option 1) selects root's repository, providing one central audit history for
privileged files. For unattended installs use either:

  sudo ./install_bedit.sh --prefix /usr/local --sudo-history root
  sudo ./install_bedit.sh --prefix /usr/local --sudo-history user

The root-controlled machine policy is `/etc/bedit/config.toml`:

  sudo_history = "root"

An administrator can later change the value to `"user"`. There is no per-user
override. Under either policy, revision metadata identifies the validated
original `SUDO_USER`; direct root edits are attributed to root. Repository
selection uses system account homes, not sudo's inherited or rewritten `HOME`.

The installer builds and installs only Rust binaries and is safe to repeat. It
does not expose an implementation selector or fallback implementation.

Linux dynamic same-session discovery uses the shared wrapper observer for Vim,
Neovim, Nano, and Emacs. Ed and this host's Pico compatibility mode do not expose
a stable second named-file descriptor. BusyBox vi is compatibility-tested through
the normal bvi command, not through a separate wrapper.

The provisional macOS lsof adapter exists, but real macOS editor boundaries and
final Stage 8D acceptance remain deferred until a Mac is available. The future
bare-bedit TUI is not implemented.
