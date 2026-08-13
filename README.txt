Bedit — Rust revision-backed editing

Bedit is implemented in Rust. The active command set is:

  bedit  repository CLI
  bed    ed wrapper
  bvi    vi wrapper
  bnvim  Neovim wrapper
  bnano  Nano wrapper
  bpico  Pico wrapper
  bemacs Emacs wrapper

Install into a user prefix with:

  ./install_bedit.sh --prefix "$HOME/.local"

The installer builds and installs only Rust binaries and is safe to repeat. It
does not expose an implementation selector or fallback implementation.

Linux dynamic same-session discovery uses the shared wrapper observer for Vim,
Neovim, Nano, and Emacs. Ed and this host's Pico compatibility mode do not expose
a stable second named-file descriptor. BusyBox vi is compatibility-tested through
the normal bvi command, not through a separate wrapper.

The provisional macOS lsof adapter exists, but real macOS editor boundaries and
final Stage 8D acceptance remain deferred until a Mac is available. The future
bare-bedit TUI is not implemented.
