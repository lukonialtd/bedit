# Sudo history ownership

Bedit reads the root-controlled machine policy from `/etc/bedit/config.toml`.
`sudo_history = "root_and_user"` is the default. Each sudo save is published
first to root's central privileged audit and then mirrored to the validated
invoker's personal repository. `"root_only"` disables the personal mirror.
Legacy `"root"` and `"user"` map to `root_only` and `root_and_user`; other values
stop before repository selection.

Sudo context is trusted only when the effective UID is 0 and `SUDO_UID` resolves
through the system account database to the same non-root account named by
`SUDO_USER`. A lone or mismatched environment value is ignored, so direct root
with stray sudo variables remains root. Root and invoking-user homes likewise
come from the account database; inherited `HOME`, including `sudo -H`/`sudo -E`
variations, does not select sudo history.

One `RuntimeIdentity` and publication target set is resolved when a CLI command
or editor session starts. Explicit and dynamically discovered files therefore
share the same actor and canonical-plus-mirror targets. Each save is observed and
prepared once. Root publication is mandatory and precedes the user mirror; a
mirror failure preserves root history and is reported after editor control is
safe. The legacy four-field access record remains unchanged. When actor differs
from history owner, an optional actor sidecar is stored under `actors/`.

For the user mirror, Bedit changes ownership only on repository directories and
objects it creates during that operation. It does not recursively change existing
repository content.

`tests/stage8f_sudo_history.sh` uses `DESTDIR`, `BEDIT_CONFIG_DIR`, and the
debug-only runtime config seam, never `/etc/bedit/config.toml`. Real two-user
boundaries use only temporary files and narrowly scoped, immediately removed
sudoers entries when needed.
