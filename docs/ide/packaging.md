# IDE-2 packaging and product integration

`bedit-ide` is the eighth trusted Bedit payload component. The existing
installer copies it into the atomic version directory and exposes
`$PREFIX/bin/bedit-ide`; uninstall removes the command and payload while leaving
the local history repository untouched. No daemon, service, socket, helper, or
repository location is installed.

The VSIX is built locally with `npm run package:vsix`. `tests/vscode_package.sh`
enforces the nine-entry allowlist. `tests/vscode_product_acceptance.sh` installs
the real Bedit payload under an isolated normal-user home, installs that VSIX
with the real VS Code CLI, and proves CLI → VS Code → CLI revisions share
`$HOME/bedit`, followed by restart, upgrade, uninstall, and reinstall.

Native macOS acceptance is prepared in `tests/vscode_product_macos.sh` for
ARM64 and Intel. It requires an absolute native VS Code executable and must run
on matching native hardware. Neither architecture is claimed executed by the
Linux IDE-2 work.

The current release workflows and metadata still describe the active v0.1.1
core release process. Before merging IDE-2 into release work, reconcile the
eighth payload and VSIX artifact/version into the reviewed release candidate
matrix. IDE-2 does not publish or alter those workflows.
