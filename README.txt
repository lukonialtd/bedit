Bedit Rust migration — Stage 7

Contents:
- Rust-default editor wrappers: bed, bvi, bnano, bemacs, bpico
- Rust-default repository CLI: bedit
- explicit Perl references: bedit-perl, bed-perl, bvi-perl, bnano-perl,
  bpico-perl, bemacs-perl
- install_me.sh for $HOME installs
- install_all.sh for /usr/local installs
- man pages in man/man1
- smoke_test.sh with isolated BEDIT_HOME validation

Cutover and rollback:

  ./install_bedit.sh --prefix "$HOME/.local" --implementation rust
  ./install_bedit.sh --prefix "$HOME/.local" --implementation perl --no-copy
  ./install_bedit.sh --prefix "$HOME/.local" --implementation rust --no-copy

The installer keeps both implementations under PREFIX/libexec/bedit and changes
only the six default symlinks. The *-perl commands always invoke the preserved
Perl reference. Rust failures are visible; there is no automatic Perl fallback.

Stage 7 does not migrate repository data, add the future bare-bedit TUI, or add
dynamic discovery of files opened inside an editor. Stage 8 remains deferred.
