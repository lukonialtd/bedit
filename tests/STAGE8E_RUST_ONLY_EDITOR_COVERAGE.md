# Stage 8E Rust-only editor coverage

Bedit is a Rust-only product. Active Perl launchers, installer modes, executable
migration copies, and live test dependencies were removed; accepted repository
format and behavior fixtures remain covered by Rust-native tests.

The command map is `bedit`, `bed -> ed`, `bvi -> vi`, `bnvim -> nvim`,
`bnano -> nano`, `bpico -> pico`, and `bemacs -> emacs`. `bnvim` is a thin
`WrapperSpec` entry using the shared session, watcher, Linux `/proc` discovery,
candidate filtering, signal, terminal, splash, and revision code.

Neovim rejects its runtime plus user config, data, cache, and state roots while
ordinary project Lua/Vimscript remains eligible. The installed Neovim passes the
bounded real same-session open/save/discovery boundary in the Stage 8E suite.

BusyBox vi is exercised through `bvi` using an isolated PATH symlink and a
bounded PTY session. It verifies an ordinary save, final flush, exact revision
count, Rust rendering, clean exit, and no modification of the system `vi`.

The provisional Stage 8D macOS implementation remains unverified on real macOS;
this stage does not change that acceptance status.
