# Trusted-fd security architecture

## Existing privileged call graph

History publication currently flows through `create_revision`, pathname-based
`Store::revisions`, `RepositoryLock::acquire`, `publish_revision`, `atomic_write`,
and index-link creation. The mirror child drops credentials, but those routines
reopen absolute descendants after validation. The installer likewise performs
destination `mkdir`, `install`, `cp`, `mv`, `ln`, redirection, and recursive
removal in the shell after pathname checks. These are the remaining TOCTOU
boundaries.

## Proposed API

The Linux implementation will expose only an owned `TrustedDir` and narrow
operations:

- `open_root()` and `open_beneath(relative_components, owner)`
- `open_or_create_dir(component, mode, owner)`
- `open_regular(component, access, owner)`
- `create_regular_exclusive(component, mode)`
- `open_lock(component)`
- `rename_noreplace(source_dir, source, destination)`
- `rename_replace_owned(source_dir, source, destination, ownership_proof)`
- `symlink(component, target)`
- `unlink_regular(component)` and `unlink_empty_dir(component)`
- `entries()` and `stat_nofollow(component)`
- `fsync()`

Every component is a single non-empty element other than `.` or `..`. Child
opens use `openat2` with `RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS |
RESOLVE_NO_MAGICLINKS`, `O_CLOEXEC`, and expected type flags. Creation uses
`mkdirat` or `O_CREAT | O_EXCL | O_NOFOLLOW`; final immutable publication uses
`renameat2(RENAME_NOREPLACE)`. Inodes are checked through their opened fds. No
unsafe pathname fallback is permitted if `openat2` is unavailable.

## Publication transaction

One repository handle owns fds for access, backups, edits, dirs, tags, and
actors. It opens and flocks the lock relative to the repository fd, enumerates
access records relative to the access fd, allocates `max + 1`, stages and syncs
all records, publishes immutable finals without replacement, updates index
entries, syncs affected directories, and then releases the lock. Root completes
and unlocks before the permanently unprivileged mirror helper begins.

## Installer helper

The shell retains option prompting and source selection only. A Rust helper
opens `/`, walks the prefix/config topology through `TrustedDir`, opens source
payloads as no-follow regular files, and performs payload copy, backups,
managed-link/shim replacement, man/config update, upgrade, and uninstall. It
never accepts an absolute destination below its initial root fd and never uses
shell destination mutation commands. Managed-file replacement requires content
or manifest proof; unexpected symlinks and special files fail closed.

Non-Linux privileged mirror publication and system installation remain
unsupported until an equivalent descriptor-confined implementation exists.
