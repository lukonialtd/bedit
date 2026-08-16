# Security regression gate

`tests/security_regressions.sh` is release-blocking. It exercises concurrent
revision publication, mirror symlink rejection with an unchanged victim,
compile-time removal of discovery marker hooks from optimized binaries,
installer rejection of a redirected prefix, and the documented sudo
`secure_path` contract.

The Rust mutation tests additionally cover canonical-first dual history and
mirror failure preservation. Real sudo boundary checks require the maintained
`bedit` and `faf` test accounts and must be run manually on a disposable host;
they must never install sudoers rules or alter `/usr/bin`.

`installer::tests` deterministically swaps `bin`, `libexec`, and uninstall
destinations after descriptor acquisition. `trusted_fs::tests` covers active
directory and lock swaps plus malicious staging, final, child, and lock
symlinks. These checkpoints exist only under `cfg(test)`.
