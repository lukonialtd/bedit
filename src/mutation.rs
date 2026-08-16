use crate::paths::{directory_key, record_name, record_path};
use crate::store::{Revision, Store};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{symlink, MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

pub struct CreatedRevision {
    pub number: u64,
    pub backup_only_fallback: bool,
    pub mirror_warning: Option<String>,
}

struct RevisionPayload<'a> {
    backup: &'a [u8],
    diff: Option<&'a [u8]>,
}

struct PreparedRevision<'a> {
    full: &'a Path,
    key: &'a str,
    leaf: &'a str,
    editor: &'a str,
    epoch: u64,
    payload: RevisionPayload<'a>,
}

pub fn write_tag(store: &Store, revision: &Revision, text: &str) -> io::Result<()> {
    let path = record_path(
        &store.config().tags,
        &revision.key,
        &revision.leaf,
        revision.number,
        't',
    );
    atomic_write(store.config(), &path, format!("{text}\n").as_bytes())
}

pub fn create_revision(
    store: &Store,
    path: &Path,
    editor: &str,
    baseline: &[u8],
    represented: &[u8],
) -> io::Result<CreatedRevision> {
    let directory = path.parent().unwrap_or(Path::new("/"));
    let leaf = path
        .file_name()
        .and_then(|v| v.to_str())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "invalid file name"))?;
    let key = directory_key(directory);
    let canonical_lock = RepositoryLock::acquire(store.config())?;
    let number = store
        .revisions()?
        .into_iter()
        .filter(|r| r.key == key && r.leaf == leaf)
        .map(|r| r.number)
        .max()
        .unwrap_or(0)
        + 1;

    let generated = generate_diff(store, path, number, baseline, represented);
    let (backup, diff, fallback) = match generated {
        Ok(diff) if !diff.is_empty() => (baseline, Some(diff), false),
        Ok(_) => (represented, None, false),
        Err(_) => (represented, None, true),
    };
    let epoch = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let prepared = PreparedRevision {
        full: path,
        key: &key,
        leaf,
        editor,
        epoch,
        payload: RevisionPayload {
            backup,
            diff: diff.as_deref(),
        },
    };
    publish_revision(store.config(), number, &prepared)?;
    drop(canonical_lock);
    let mirror_warning = store.mirror_config().and_then(|mirror| {
        publish_mirror(mirror, &prepared)
            .err()
            .map(|error| format!("user history mirror failed: {error}"))
    });
    Ok(CreatedRevision {
        number,
        backup_only_fallback: fallback,
        mirror_warning,
    })
}

fn allocate_and_publish(
    config: &crate::config::Config,
    prepared: &PreparedRevision<'_>,
) -> io::Result<()> {
    let _lock = RepositoryLock::acquire(config)?;
    let revisions = Store::new(config.clone()).revisions()?;
    let number = revisions
        .into_iter()
        .filter(|revision| revision.key == prepared.key && revision.leaf == prepared.leaf)
        .map(|revision| revision.number)
        .max()
        .unwrap_or(0)
        + 1;
    publish_revision(config, number, prepared)
}

fn publish_mirror(
    config: &crate::config::Config,
    prepared: &PreparedRevision<'_>,
) -> io::Result<()> {
    let Some((uid, gid)) = config.ownership else {
        return allocate_and_publish(config, prepared);
    };
    config.validate_repository_topology()?;
    #[cfg(not(target_os = "linux"))]
    {
        let _ = (uid, gid, prepared);
        return Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "secure privileged user-history mirroring is currently supported only on Linux; use root_only",
        ));
    }
    #[cfg(target_os = "linux")]
    unsafe {
        let pid = libc::fork();
        if pid < 0 {
            return Err(io::Error::last_os_error());
        }
        if pid == 0 {
            let ok = libc::setgroups(0, std::ptr::null()) == 0
                && libc::setgid(gid) == 0
                && libc::setuid(uid) == 0
                && libc::geteuid() == uid
                && libc::getegid() == gid;
            let mut unprivileged = config.clone();
            unprivileged.ownership = None;
            let code = if ok && allocate_and_publish(&unprivileged, prepared).is_ok() {
                0
            } else {
                1
            };
            libc::_exit(code);
        }
        let mut status = 0;
        loop {
            if libc::waitpid(pid, &mut status, 0) >= 0 {
                break;
            }
            let error = io::Error::last_os_error();
            if error.kind() != io::ErrorKind::Interrupted {
                return Err(error);
            }
        }
        if libc::WIFEXITED(status) && libc::WEXITSTATUS(status) == 0 {
            Ok(())
        } else {
            Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "secure unprivileged mirror publisher rejected the repository",
            ))
        }
    }
}

struct RepositoryLock(File);

impl RepositoryLock {
    fn acquire(config: &crate::config::Config) -> io::Result<Self> {
        config.create_dir_all(&config.root)?;
        config.validate_repository_topology()?;
        let path = config.root.join(".bedit-publication.lock");
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .mode(0o600)
            .custom_flags(libc::O_CLOEXEC | libc::O_NOFOLLOW)
            .open(path)?;
        let metadata = file.metadata()?;
        if !metadata.file_type().is_file() || metadata.nlink() != 1 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "unsafe repository lock inode",
            ));
        }
        loop {
            if unsafe { libc::flock(std::os::fd::AsRawFd::as_raw_fd(&file), libc::LOCK_EX) } == 0 {
                return Ok(Self(file));
            }
            let error = io::Error::last_os_error();
            if error.kind() != io::ErrorKind::Interrupted {
                return Err(error);
            }
        }
    }
}

impl Drop for RepositoryLock {
    fn drop(&mut self) {
        unsafe { libc::flock(std::os::fd::AsRawFd::as_raw_fd(&self.0), libc::LOCK_UN) };
    }
}

pub fn replace_live(path: &Path, data: &[u8]) -> io::Result<()> {
    let parent = path.parent().unwrap_or(Path::new("."));
    let nonce = nonce();
    let staged = parent.join(format!(".bedit-restore-{}-{nonce}", std::process::id()));
    let permissions = fs::metadata(path)?.permissions();
    let result = (|| {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .custom_flags(libc::O_CLOEXEC | libc::O_NOFOLLOW)
            .open(&staged)?;
        file.write_all(data)?;
        file.sync_all()?;
        fs::set_permissions(&staged, permissions)?;
        fs::rename(&staged, path)
    })();
    let _ = fs::remove_file(staged);
    result
}

pub fn restore_revision(
    store: &Store,
    revision: &Revision,
    rendered: bool,
    editor: &str,
) -> io::Result<CreatedRevision> {
    let path = &revision.access.path;
    let live = fs::read(path)?;
    let mut same_file: Vec<_> = store
        .revisions()?
        .into_iter()
        .filter(|r| r.access.path == *path)
        .collect();
    same_file.sort_by_key(|r| r.number);
    let latest = same_file
        .last()
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "revision not found"))?;
    let represented = store.render(latest)?;
    let sync_warning = if represented != live {
        create_revision(store, path, "sync", &represented, &live)?.mirror_warning
    } else {
        None
    };
    let target = if rendered {
        store.render(revision)?
    } else {
        fs::read(&revision.backup)?
    };
    replace_live(path, &target)?;
    match create_revision(store, path, editor, &live, &target) {
        Ok(mut created) => {
            created.mirror_warning = match (sync_warning, created.mirror_warning) {
                (Some(first), Some(second)) => Some(format!("{first}; {second}")),
                (Some(warning), None) | (None, Some(warning)) => Some(warning),
                (None, None) => None,
            };
            Ok(created)
        }
        Err(error) => {
            let _ = replace_live(path, &live);
            Err(error)
        }
    }
}

fn publish_revision(
    config: &crate::config::Config,
    number: u64,
    prepared: &PreparedRevision<'_>,
) -> io::Result<()> {
    let PreparedRevision {
        full,
        key,
        leaf,
        editor,
        epoch,
        payload,
    } = prepared;
    for directory in [&config.access, &config.backups, &config.edits, &config.dirs] {
        config.create_dir_all(directory)?;
    }
    let branch = config.dirs.join(key);
    config.create_dir_all(&branch)?;
    atomic_write(
        config,
        &branch.join(".branch"),
        format!("{}\n", full.parent().unwrap().display()).as_bytes(),
    )?;

    let backup_path = record_path(&config.backups, key, leaf, number, 'b');
    let diff_path = record_path(&config.edits, key, leaf, number, 'd');
    let access_path = record_path(&config.access, key, leaf, number, 'a');
    let mut created = Vec::<PathBuf>::new();
    let result = (|| {
        atomic_write(config, &backup_path, payload.backup)?;
        created.push(backup_path.clone());
        if let Some(bytes) = payload.diff {
            atomic_write(config, &diff_path, bytes)?;
            created.push(diff_path.clone());
        }
        let stamp = timestamp(*epoch);
        atomic_write(
            config,
            &access_path,
            format!("{epoch}\t{stamp}\t{}\t{editor}\n", full.display()).as_bytes(),
        )?;
        created.push(access_path.clone());
        if config.actor != config.history_owner {
            let actor_path = record_path(&config.actors, key, leaf, number, 'u');
            atomic_write(
                config,
                &actor_path,
                format!("{}\n", config.actor).as_bytes(),
            )?;
            created.push(actor_path);
        }
        link(config, &branch, leaf, number, 'b', &backup_path)?;
        if payload.diff.is_some() {
            link(config, &branch, leaf, number, 'd', &diff_path)?;
        }
        link(config, &branch, leaf, number, 'a', &access_path)?;
        Ok(())
    })();
    if result.is_err() {
        for path in created {
            let _ = fs::remove_file(path);
        }
        for kind in ['a', 'b', 'd'] {
            let _ = fs::remove_file(
                branch.join(record_name("", leaf, number, kind).trim_start_matches("::_::")),
            );
        }
    }
    result
}

fn link(
    config: &crate::config::Config,
    branch: &Path,
    leaf: &str,
    number: u64,
    kind: char,
    target: &Path,
) -> io::Result<()> {
    let path = branch.join(format!("{leaf}::_::{number}::_::{kind}"));
    let _ = fs::remove_file(&path);
    symlink(target, &path)?;
    config.own_symlink(&path)
}

fn generate_diff(
    store: &Store,
    path: &Path,
    number: u64,
    baseline: &[u8],
    represented: &[u8],
) -> io::Result<Vec<u8>> {
    let left = store.config().root.join(format!(
        ".rust-write-left-{}-{number}-{}",
        std::process::id(),
        nonce()
    ));
    let right = store.config().root.join(format!(
        ".rust-write-right-{}-{number}-{}",
        std::process::id(),
        nonce()
    ));
    fs::write(&left, baseline)?;
    fs::write(&right, represented)?;
    let output = Command::new("diff")
        .args(["-u", "--"])
        .arg(&left)
        .arg(&right)
        .output();
    let _ = fs::remove_file(&left);
    let _ = fs::remove_file(&right);
    let output = output?;
    match output.status.code() {
        Some(0 | 1) => {
            let mut text = String::from_utf8_lossy(&output.stdout).into_owned();
            if let Some(end) = text.find('\n') {
                text.replace_range(..end, &format!("--- {}@before", path.display()));
                if let Some(start) = text[end + 1..].find("+++ ").map(|v| v + end + 1) {
                    if let Some(finish) = text[start..].find('\n').map(|v| v + start) {
                        text.replace_range(start..finish, &format!("+++ {}@saved", path.display()));
                    }
                }
            }
            Ok(text.into_bytes())
        }
        _ => Err(io::Error::other("diff generation failed")),
    }
}

fn atomic_write(config: &crate::config::Config, path: &Path, data: &[u8]) -> io::Result<()> {
    let parent = path.parent().unwrap_or(Path::new("."));
    config.create_dir_all(parent)?;
    let staged = parent.join(format!(".bedit-write-{}-{}", std::process::id(), nonce()));
    config.validate_repository_topology()?;
    if fs::symlink_metadata(path)
        .is_ok_and(|metadata| metadata.file_type().is_symlink() || !metadata.is_file())
    {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            format!("unsafe publication destination: {}", path.display()),
        ));
    }
    let result = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .custom_flags(libc::O_CLOEXEC | libc::O_NOFOLLOW)
        .open(&staged)
        .and_then(|mut file| {
            file.write_all(data)?;
            file.sync_all()
        })
        .and_then(|_| config.own(&staged))
        .and_then(|_| fs::rename(&staged, path));
    let _ = fs::remove_file(staged);
    result?;
    Ok(())
}

fn timestamp(epoch: u64) -> String {
    Command::new("date")
        .args(["-u", "-d", &format!("@{epoch}"), "+%Y-%m-%d %H:%M:%S +0000"])
        .output()
        .ok()
        .filter(|v| v.status.success())
        .map(|v| String::from_utf8_lossy(&v.stdout).trim().to_owned())
        .unwrap_or_default()
}

fn nonce() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;

    #[test]
    fn root_policy_history_can_distinguish_two_sudo_actors() {
        let base = std::env::temp_dir().join(format!("bedit-actors-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/privileged.conf");
        let mut config = Config::load(base.join("store"), &base.join("missing"), &base).unwrap();
        fs::create_dir_all(&config.root).unwrap();
        config.history_owner = "root".into();
        config.actor = "luke".into();
        let first = Store::new(config.clone());
        create_revision(&first, &path, "vi", b"one\n", b"two\n").unwrap();
        config.actor = "pat".into();
        let second = Store::new(config);
        create_revision(&second, &path, "vi", b"two\n", b"three\n").unwrap();
        let revisions = second.revisions().unwrap();
        assert_eq!(
            revisions
                .iter()
                .map(|r| r.actor.as_str())
                .collect::<Vec<_>>(),
            ["luke", "pat"]
        );
        for revision in &revisions {
            let access = record_path(
                &second.config().access,
                &revision.key,
                &revision.leaf,
                revision.number,
                'a',
            );
            assert_eq!(
                fs::read_to_string(access)
                    .unwrap()
                    .trim_end()
                    .split('\t')
                    .count(),
                4
            );
        }
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn canonical_revision_is_preserved_and_equivalently_mirrored() {
        let base = std::env::temp_dir().join(format!("bedit-dual-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/privileged.conf");
        let mut root = Config::load(base.join("root-store"), &base.join("missing"), &base).unwrap();
        root.history_owner = "root".into();
        root.actor = "faf".into();
        fs::create_dir_all(&root.root).unwrap();
        let mut user = Config::load(base.join("faf-store"), &base.join("missing"), &base).unwrap();
        user.history_owner = "faf".into();
        user.actor = "faf".into();
        fs::create_dir_all(&user.root).unwrap();
        create_revision(
            &Store::new(user.clone()),
            &path,
            "vi",
            b"older\n",
            b"before\n",
        )
        .unwrap();
        let store = Store::with_mirror(root, user);

        let made = create_revision(&store, &path, "vi", b"before\n", b"after\n").unwrap();
        assert!(made.mirror_warning.is_none());
        let root_revision = store.revisions().unwrap().pop().unwrap();
        let user_revision = Store::new(store.mirror_config().unwrap().clone())
            .revisions()
            .unwrap()
            .pop()
            .unwrap();
        assert_eq!(root_revision.actor, "faf");
        assert_eq!(user_revision.actor, "faf");
        assert_eq!(root_revision.number, 1);
        assert_eq!(user_revision.number, 2);
        assert_eq!(root_revision.access.epoch, user_revision.access.epoch);
        assert_eq!(store.render(&root_revision).unwrap(), b"after\n");
        assert_eq!(
            Store::new(store.mirror_config().unwrap().clone())
                .render(&user_revision)
                .unwrap(),
            b"after\n"
        );
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn mirror_failure_keeps_canonical_revision_and_reports_partial_success() {
        let base = std::env::temp_dir().join(format!("bedit-mirror-fail-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/privileged.conf");
        let mut root = Config::load(base.join("root-store"), &base.join("missing"), &base).unwrap();
        root.history_owner = "root".into();
        root.actor = "faf".into();
        let mut user = Config::load(base.join("blocked"), &base.join("missing"), &base).unwrap();
        user.history_owner = "faf".into();
        user.actor = "faf".into();
        fs::write(&user.root, "not a directory").unwrap();
        let store = Store::with_mirror(root, user);

        let made = create_revision(&store, &path, "vi", b"before\n", b"after\n").unwrap();
        assert!(made.mirror_warning.unwrap().contains("mirror failed"));
        assert_eq!(store.revisions().unwrap().len(), 1);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn canonical_failure_never_publishes_user_only_revision() {
        let base = std::env::temp_dir().join(format!("bedit-root-fail-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/privileged.conf");
        let root = Config::load(base.join("blocked"), &base.join("missing"), &base).unwrap();
        fs::write(&root.root, "not a directory").unwrap();
        let user = Config::load(base.join("user-store"), &base.join("missing"), &base).unwrap();
        let user_store = Store::new(user.clone());
        let store = Store::with_mirror(root, user);

        assert!(create_revision(&store, &path, "vi", b"before\n", b"after\n").is_err());
        assert!(user_store.revisions().unwrap().is_empty());
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn two_sudo_users_share_root_history_without_personal_leakage() {
        let base = std::env::temp_dir().join(format!("bedit-two-users-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/privileged.conf");
        let root_path = base.join("root-store");
        for (actor, personal, before, after) in [
            (
                "bedit",
                "bedit-store",
                b"one\n".as_slice(),
                b"two\n".as_slice(),
            ),
            (
                "faf",
                "faf-store",
                b"two\n".as_slice(),
                b"three\n".as_slice(),
            ),
        ] {
            let mut root = Config::load(root_path.clone(), &base.join("missing"), &base).unwrap();
            root.history_owner = "root".into();
            root.actor = actor.into();
            let mut user = Config::load(base.join(personal), &base.join("missing"), &base).unwrap();
            user.history_owner = actor.into();
            user.actor = actor.into();
            create_revision(&Store::with_mirror(root, user), &path, "vi", before, after).unwrap();
        }
        let root = Store::new(Config::load(root_path, &base.join("missing"), &base).unwrap());
        let mut bedit_config =
            Config::load(base.join("bedit-store"), &base.join("missing"), &base).unwrap();
        bedit_config.history_owner = "bedit".into();
        let bedit = Store::new(bedit_config);
        let mut faf_config =
            Config::load(base.join("faf-store"), &base.join("missing"), &base).unwrap();
        faf_config.history_owner = "faf".into();
        let faf = Store::new(faf_config);
        assert_eq!(
            root.revisions()
                .unwrap()
                .iter()
                .map(|r| r.actor.as_str())
                .collect::<Vec<_>>(),
            ["bedit", "faf"]
        );
        assert_eq!(
            bedit
                .revisions()
                .unwrap()
                .iter()
                .map(|r| r.actor.as_str())
                .collect::<Vec<_>>(),
            ["bedit"]
        );
        assert_eq!(
            faf.revisions()
                .unwrap()
                .iter()
                .map(|r| r.actor.as_str())
                .collect::<Vec<_>>(),
            ["faf"]
        );
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn sudo_restore_mutates_live_once_and_publishes_to_both_targets() {
        let base = std::env::temp_dir().join(format!("bedit-dual-restore-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/privileged.conf");
        fs::write(&path, "after\n").unwrap();
        let mut root = Config::load(base.join("root-store"), &base.join("missing"), &base).unwrap();
        root.history_owner = "root".into();
        root.actor = "faf".into();
        fs::create_dir_all(&root.root).unwrap();
        let mut user = Config::load(base.join("faf-store"), &base.join("missing"), &base).unwrap();
        user.history_owner = "faf".into();
        user.actor = "faf".into();
        let store = Store::with_mirror(root, user);
        create_revision(&store, &path, "vi", b"before\n", b"after\n").unwrap();
        let revision = store.revisions().unwrap().pop().unwrap();
        restore_revision(&store, &revision, false, "restore-backup").unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"before\n");
        assert_eq!(store.revisions().unwrap().len(), 2);
        assert_eq!(
            Store::new(store.mirror_config().unwrap().clone())
                .revisions()
                .unwrap()
                .len(),
            2
        );
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn concurrent_writers_publish_unique_complete_revisions() {
        let base = std::env::temp_dir().join(format!("bedit-concurrent-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/shared.txt");
        let config = Config::load(base.join("store"), &base.join("missing"), &base).unwrap();
        let mut writers = Vec::new();
        for value in 0..16 {
            let path = path.clone();
            let config = config.clone();
            writers.push(std::thread::spawn(move || {
                let content = format!("writer-{value}\n");
                create_revision(
                    &Store::new(config),
                    &path,
                    "vi",
                    content.as_bytes(),
                    content.as_bytes(),
                )
                .unwrap();
            }));
        }
        for writer in writers {
            writer.join().unwrap();
        }
        let store = Store::new(config);
        let revisions = store.revisions().unwrap();
        assert_eq!(revisions.len(), 16);
        assert_eq!(
            revisions
                .iter()
                .map(|revision| revision.number)
                .collect::<Vec<_>>(),
            (1..=16).collect::<Vec<_>>()
        );
        let mut contents = revisions
            .iter()
            .map(|revision| String::from_utf8(store.render(revision).unwrap()).unwrap())
            .collect::<Vec<_>>();
        contents.sort();
        let mut expected = (0..16)
            .map(|value| format!("writer-{value}\n"))
            .collect::<Vec<_>>();
        expected.sort();
        assert_eq!(contents, expected);
        assert!(fs::read_dir(&store.config().root)
            .unwrap()
            .all(|entry| !entry
                .unwrap()
                .file_name()
                .to_string_lossy()
                .starts_with(".bedit-write-")));
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn mirror_root_symlink_fails_without_touching_victim() {
        let base = std::env::temp_dir().join(format!("bedit-mirror-link-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("work")).unwrap();
        fs::create_dir_all(base.join("victim")).unwrap();
        fs::write(base.join("victim/sentinel"), "unchanged\n").unwrap();
        let path = base.join("work/privileged.conf");
        let root = Config::load(base.join("root-store"), &base.join("missing"), &base).unwrap();
        let user = Config::load(base.join("user-store"), &base.join("missing"), &base).unwrap();
        symlink(base.join("victim"), &user.root).unwrap();
        let made = create_revision(
            &Store::with_mirror(root, user),
            &path,
            "vi",
            b"before\n",
            b"after\n",
        )
        .unwrap();
        assert!(made.mirror_warning.is_some());
        assert_eq!(
            fs::read(base.join("victim/sentinel")).unwrap(),
            b"unchanged\n"
        );
        assert_eq!(fs::read_dir(base.join("victim")).unwrap().count(), 1);
        fs::remove_dir_all(base).unwrap();
    }
}
