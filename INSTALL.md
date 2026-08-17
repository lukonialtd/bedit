# Installing Bedit

No Rust toolchain is needed for a prebuilt release. Extract the archive and run:

```sh
./install_bedit.sh
```

Secure installation currently requires Linux. macOS archives provide native
metadata commands and a read-only history model, but CLI/TUI startup,
installation, and repository mutation fail closed until macOS has an equivalent
trusted descriptor backend.
They do not claim system installation, user-history publication, or privileged
`root_and_user` mirroring.

The interactive installer defaults to a named-command user installation under
`~/.local`; system/all-users installation defaults to transparent integration.
Transparent mode installs every supported blocking shim even when its editor is
absent, and resolves the real executable safely at invocation time. Use
`./install_bedit.sh --help` for unattended user/system,
named/transparent, sudo-history, PATH, upgrade, and uninstall options.

For a source checkout, build all release binaries and use the same installer:

```sh
cargo build --release
./install_bedit.sh --from-build target/release
```

The installer never deletes Bedit history. System installs use `/usr/local` and
never overwrite `/usr/bin`. It rejects symlinks and unexpected non-directory
components in the prefix, bin, libexec, man, and configuration topology rather
than following them during a privileged install.

Transparent sudo interception depends on command resolution, not merely on a
successful installation. Sudo commonly supplies a configured `secure_path`; its
`/usr/local/bin` entry must precede `/usr/bin` for the default system shim to
intercept `sudo vi`. Bedit does not modify sudoers. Verify both contexts:

```sh
command -v vi
sudo sh -c 'command -v vi'
```

Absolute editor paths and custom sudo policies can bypass Bedit. Use named
commands explicitly or adjust administrator-controlled PATH policy after local
review.

## License

Bedit is licensed under the GNU General Public License v3.0 or later
(GPL-3.0-or-later). The complete licence text is included in `LICENSE`.
