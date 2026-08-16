Bedit — Rust revision-backed editing

Bedit is implemented in Rust. Bare interactive `bedit` opens the terminal UI;
the existing history, search, diff, tag, goto, restore, and listing CLI options
remain available for scripts.

NORMAL INSTALL (NO RUST OR CARGO)

Download the archive for your platform from GitHub Releases, verify it against
SHA256SUMS, unpack it, and run the included installer:

  tar -xzf bedit-linux-x86_64.tar.gz
  cd bedit-linux-x86_64
  ./install_bedit.sh

The interactive installer asks whether to install for this user or all users,
whether to use named or transparent editor commands, and how sudo edits should
select history. Non-interactive defaults are user scope, named mode, and root
sudo-history policy.

Prebuilt archives are produced for Linux x86_64/ARM64 and macOS Intel/Apple
Silicon. GitHub release provenance can be checked with `gh attestation verify`.
macOS packaging support does not by itself close the provisional real-editor
verification status described below.

BUILD IT YOURSELF

  git clone <Bedit repository URL>
  cd bedit
  cargo build --release
  ./install_bedit.sh --from-build target/release

This is the same installer used by prebuilt releases. See BUILDING.md.

INSTALL LAYOUTS

User scope defaults to:

  ~/.local/bin
  ~/.local/libexec/bedit

System scope defaults to:

  /usr/local/bin
  /usr/local/libexec/bedit

System installation normally uses sudo. Bedit never installs into or overwrites
`/usr/bin`. If `~/.local/bin` is absent from PATH, the installer prints the exact
line to add and modifies `.bashrc` or `.zshrc` only after explicit approval.

EDITOR MODES

Named mode (the default) installs:

  bedit  bed  bvi  bnvim  bnano  bpico  bemacs

They protect ed, vi, Neovim, Nano, Pico, and Emacs respectively. Transparent
mode also installs `ed`, `vi`, `nvim`, `nano`, `pico`, and `emacs` shims in the
selected command directory when the real editor is found. Each shim records the
resolved underlying editor path, so it cannot recurse through itself. Removing
the shim immediately reveals the next real editor on PATH. Missing editors are
reported but do not fail named installation.

Useful unattended examples:

  ./install_bedit.sh --non-interactive --scope user --mode named
  sudo ./install_bedit.sh --non-interactive --scope system --mode transparent
  sudo ./install_bedit.sh --non-interactive --scope system --sudo-history root_only

SUDO HISTORY

The machine policy is `/etc/bedit/config.toml` and defaults to:

  sudo_history = "root_and_user"

The default publishes each validated sudo save first to root's central privileged
audit and then mirrors the same event into the invoking user's personal history.
`sudo_history = "root_only"` keeps only the mandatory root audit. Legacy `root`
and `user` spellings are read as `root_only` and `root_and_user` during the
pre-release transition. A user-only installation does not request privilege
merely to change `/etc`; an administrator can set the machine policy later.
There is no per-user override.

UPGRADE AND UNINSTALL

Run the same installer again to upgrade. It validates all seven binaries before
atomically switching the shared payload, backs up unrelated command files before
replacement, and cleans obsolete transparent shims when modes change.

  ./install_bedit.sh --scope user --uninstall --non-interactive
  sudo ./install_bedit.sh --scope system --uninstall --non-interactive

Uninstall removes only Bedit-owned commands, shims, manual pages, and support
payload. It restores replaced command files and preserves all Bedit history and
the machine config. `--purge-config` removes the config only when explicitly
combined with uninstall; history is still preserved.

PLATFORM STATUS

Linux editor boundaries cover Vim/vi, BusyBox vi, Neovim, Nano, Emacs, and ed or
Pico where their same-session capabilities apply. The macOS discovery adapter
and release targets exist, but real macOS editor-boundary acceptance remains
provisional until tested on actual Macs. Prebuilt artifact creation does not
change that verification status.
