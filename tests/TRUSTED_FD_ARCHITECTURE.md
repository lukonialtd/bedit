# Trusted-fd security architecture

## Migrated privileged call graph

History publication and enumeration open one trusted repository root and use
owned descriptors for every record directory, lock, staging file, immutable
final, tag, actor, and index link. Rendering reopens records through the same
trusted-root rules. The mirror child permanently drops groups, GID, and UID
before opening the invoking user's trusted repository.

`install_bedit.sh` now performs option parsing, prompting, source selection, and
user shell-startup orchestration only. Its internal Rust helper owns prefix,
payload, manpage, machine-config, backup, upgrade, and uninstall mutations.

## TrustedDir API

The shared Linux/macOS implementation exposes only an owned `TrustedDir` and narrow
operations (the names below match the current Rust API):

- `open_absolute(path)` and `open_or_create_absolute(path, mode)`
- `child_dir(component)` and `child_dir_create(component, mode)`
- `descendant_dir_create(relative_components, mode)`
- `open_regular(component, writable)` and `open_source_regular(component)`
- `create_file(component, mode)` and `open_or_create_regular(component, mode)`
- `write_noreplace(component, data, mode)` and `write_replace(component, data, mode)`
- `rename_noreplace(source, destination)` and `rename_replace(source, destination)`
- `symlink_noreplace(component, target)` and `symlink_replace(component, staging, target)`
- `unlink_file(component)` and `remove_empty_dir(component)`
- `entries()` and `stat_nofollow(component)`
- `fsync()`

Every component is a single non-empty element other than `.` or `..`. Child
opens use `openat2` with `RESOLVE_BENEATH | RESOLVE_NO_SYMLINKS |
RESOLVE_NO_MAGICLINKS`, `O_CLOEXEC`, and expected type flags. Creation uses
`mkdirat` or `O_CREAT | O_EXCL | O_NOFOLLOW`; final immutable publication uses
`renameat2(RENAME_NOREPLACE)` on Linux. Inodes are checked through their opened
fds. No unsafe pathname fallback is permitted if `openat2` is unavailable.

On macOS, absolute roots and descendants are walked from an opened `/` one
validated component at a time. Each `openat` uses `O_DIRECTORY` for directories,
`O_NOFOLLOW` for the unresolved component, and `O_CLOEXEC`; opened objects are
then checked with `fstat`. `mkdirat`, `fstatat(AT_SYMLINK_NOFOLLOW)`, `unlinkat`,
`symlinkat`, and `renameat` remain relative to retained trusted directory fds.
Immutable publication uses `renameatx_np(RENAME_EXCL)`, never an existence check
followed by rename. Staging uses `O_CREAT | O_EXCL | O_NOFOLLOW`, regular-file
and single-link validation, file sync, atomic publication, and directory sync.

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

The helper validates every payload as a no-follow regular executable before it
opens or creates the destination prefix. Existing unrelated commands move to
same-directory backups without replacement. Recursive uninstall opens every
directory and never traverses a symlink.

## Deterministic races and portability

Unit-only checkpoints swap installer `bin`, installer `libexec`, and uninstall
`bin` paths after descriptor acquisition. Foundation tests also swap record and
lock paths and pre-place malicious staging, final, and lock symlinks. The real
sudo matrix deterministically repeats child-path, lock, staging, and final-name
attacks against the permanently unprivileged mirror publisher for both invoking
users. Each operation remains attached to its original inode or fails closed,
with an independent victim sentinel asserted unchanged.

Installer checkpoints are compiled only into Rust unit-test builds. The two
sudo-matrix checkpoints are debug-only, require `BEDIT_TESTING=1`, and are
verified absent from release binaries. Linux uses `openat2` resolution
constraints and `renameat2(RENAME_NOREPLACE)`. macOS uses the component walk and
`renameatx_np(RENAME_EXCL)` described above. Native macOS release validation
covers adversarial filesystem cases, concurrent publication, real editor
history, presentation, and a user-prefix install. macOS privileged mirroring
and system installation remain explicit unsupported boundaries. Other
non-Linux Unix targets retain the unsupported trusted-filesystem backend.
