# Bedit for VS Code

Protect successful saves of local files in the same local Bedit repository used
by Bedit's command-line editor integrations. Install Bedit first, then install
this VSIX. The extension discovers the local normal-user `bedit-ide` executable
and never writes repository records itself.

Supported initially: normal-user local files on macOS ARM64, macOS Intel, and
Linux x86_64. Remote SSH, Dev Containers, WSL remote extension hosts, virtual
workspaces, VS Code Web, Windows, and privileged/root editing are unsupported
and fail closed.

Use **Bedit: Show Status** for the active executable, protocol and Bedit version,
capability state, and current protection status. The optional executable setting
must be an absolute user/global path; workspace values are ignored.

License: GPL-3.0-or-later. Source and full license text:
<https://github.com/lukemcneice/bedit>.
