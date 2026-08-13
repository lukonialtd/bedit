# Sudo history ownership

Bedit reads the root-controlled machine policy from `/etc/bedit/config.toml`.
`sudo_history = "root"` is the default and consolidates privileged-file history
in root's Bedit repository; `"user"` routes it to the invoking account's Bedit
repository. Unknown or malformed values stop before repository selection.

Sudo context is trusted only when the effective UID is 0 and `SUDO_UID` resolves
through the system account database to the same non-root account named by
`SUDO_USER`. A lone or mismatched environment value is ignored, so direct root
with stray sudo variables remains root. Root and invoking-user homes likewise
come from the account database; inherited `HOME`, including `sudo -H`/`sudo -E`
variations, does not select sudo history.

One `RuntimeIdentity` is resolved when a CLI command or editor session starts.
The session's explicit and dynamically discovered files therefore share the
same repository owner and actor. The legacy four-field access record remains
unchanged. When actor differs from history owner, an optional actor sidecar is
stored under `actors/`; readers without sidecar support continue to read the
repository, while current history/listing output shows the recorded actor.

For `sudo_history = "user"`, Bedit changes ownership only on repository
directories and objects it creates during that operation. It does not recursively
change existing repository content.

`tests/stage8f_sudo_history.sh` uses `DESTDIR`, `BEDIT_CONFIG_DIR`, and the
debug-only runtime config seam, never `/etc/bedit/config.toml`. Passwordless sudo
is unavailable on the development host, so a real sudo boundary is deferred;
the identity/account matrix and publication behavior use injected accounts.
