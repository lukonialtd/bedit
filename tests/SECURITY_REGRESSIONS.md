# Security regression gate

`tests/security_regressions.sh` is release-blocking. It exercises concurrent
revision publication, mirror symlink rejection with an unchanged victim,
compile-time removal of discovery marker hooks from optimized binaries,
installer rejection of a redirected prefix, and the documented sudo
`secure_path` contract.

The Rust mutation tests additionally cover canonical-first dual history and
mirror failure preservation. `tests/real_sudo_trusted_fd.sh` exercises the real
root boundary with the maintained `bedit` and `faf` accounts. It quarantines
and restores their existing repositories, uses only `/tmp` victims, installs no
sudoers rules, and never alters `/usr/bin`.

`installer::tests` deterministically swaps `bin`, `libexec`, and uninstall
destinations after descriptor acquisition. `trusted_fs::tests` covers active
directory and lock swaps plus malicious staging, final, child, and lock
symlinks. The unit-test checkpoints exist only under `cfg(test)`. The sudo
matrix's active-publication and deterministic-staging hooks exist only in debug
builds and additionally require `BEDIT_TESTING=1`; the release gate proves all
hook names absent from optimized binaries.
