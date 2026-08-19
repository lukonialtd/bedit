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
# Durable IDE restore journal trust boundary

The IDE restore journal is local repository metadata. Bedit opens the repository
through the trusted descriptor-relative filesystem and rejects malformed,
oversized, non-canonical, unknown-field, stale, and semantically inconsistent
records. Recovery cross-checks selected, drift, and restore revisions against
authoritative access records and rendered content, and cleanup derives exact
artifact names from the validated operation identity.

This validation is structural and semantic, not cryptographic authentication of
the user's repository. Bedit does not claim resistance to an attacker who can
arbitrarily rewrite all mutually consistent journal and repository artifacts
under the user's own repository permissions.
