use crate::paths::{directory_key, record_name, record_path};
use crate::store::{Revision, Store};
use std::fs;
use std::io;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

pub struct CreatedRevision {
    pub number: u64,
    pub backup_only_fallback: bool,
}

struct RevisionPayload<'a> {
    backup: &'a [u8],
    diff: Option<&'a [u8]>,
}

pub fn write_tag(store: &Store, revision: &Revision, text: &str) -> io::Result<()> {
    let path = record_path(
        &store.config().tags,
        &revision.key,
        &revision.leaf,
        revision.number,
        't',
    );
    atomic_write(store, &path, format!("{text}\n").as_bytes())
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
    publish_revision(
        store,
        path,
        &key,
        leaf,
        number,
        editor,
        RevisionPayload {
            backup,
            diff: diff.as_deref(),
        },
    )?;
    Ok(CreatedRevision {
        number,
        backup_only_fallback: fallback,
    })
}

pub fn replace_live(path: &Path, data: &[u8]) -> io::Result<()> {
    let parent = path.parent().unwrap_or(Path::new("."));
    let nonce = nonce();
    let staged = parent.join(format!(".bedit-restore-{}-{nonce}", std::process::id()));
    let permissions = fs::metadata(path)?.permissions();
    let result = (|| {
        fs::write(&staged, data)?;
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
    if represented != live {
        create_revision(store, path, "sync", &represented, &live)?;
    }
    let target = if rendered {
        store.render(revision)?
    } else {
        fs::read(&revision.backup)?
    };
    replace_live(path, &target)?;
    match create_revision(store, path, editor, &live, &target) {
        Ok(created) => Ok(created),
        Err(error) => {
            let _ = replace_live(path, &live);
            Err(error)
        }
    }
}

fn publish_revision(
    store: &Store,
    full: &Path,
    key: &str,
    leaf: &str,
    number: u64,
    editor: &str,
    payload: RevisionPayload<'_>,
) -> io::Result<()> {
    let config = store.config();
    for directory in [&config.access, &config.backups, &config.edits, &config.dirs] {
        config.create_dir_all(directory)?;
    }
    let branch = config.dirs.join(key);
    config.create_dir_all(&branch)?;
    atomic_write(
        store,
        &branch.join(".branch"),
        format!("{}\n", full.parent().unwrap().display()).as_bytes(),
    )?;

    let backup_path = record_path(&config.backups, key, leaf, number, 'b');
    let diff_path = record_path(&config.edits, key, leaf, number, 'd');
    let access_path = record_path(&config.access, key, leaf, number, 'a');
    let mut created = Vec::<PathBuf>::new();
    let result = (|| {
        atomic_write(store, &backup_path, payload.backup)?;
        created.push(backup_path.clone());
        if let Some(bytes) = payload.diff {
            atomic_write(store, &diff_path, bytes)?;
            created.push(diff_path.clone());
        }
        let epoch = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
        let stamp = timestamp(epoch);
        atomic_write(
            store,
            &access_path,
            format!("{epoch}\t{stamp}\t{}\t{editor}\n", full.display()).as_bytes(),
        )?;
        created.push(access_path.clone());
        if config.actor != config.history_owner {
            let actor_path = record_path(&config.actors, key, leaf, number, 'u');
            atomic_write(store, &actor_path, format!("{}\n", config.actor).as_bytes())?;
            created.push(actor_path);
        }
        link(store, &branch, leaf, number, 'b', &backup_path)?;
        if payload.diff.is_some() {
            link(store, &branch, leaf, number, 'd', &diff_path)?;
        }
        link(store, &branch, leaf, number, 'a', &access_path)?;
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
    store: &Store,
    branch: &Path,
    leaf: &str,
    number: u64,
    kind: char,
    target: &Path,
) -> io::Result<()> {
    let path = branch.join(format!("{leaf}::_::{number}::_::{kind}"));
    let _ = fs::remove_file(&path);
    symlink(target, &path)?;
    store.config().own_symlink(&path)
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

fn atomic_write(store: &Store, path: &Path, data: &[u8]) -> io::Result<()> {
    let parent = path.parent().unwrap_or(Path::new("."));
    store.config().create_dir_all(parent)?;
    let staged = parent.join(format!(".bedit-write-{}-{}", std::process::id(), nonce()));
    let result = fs::write(&staged, data)
        .and_then(|_| store.config().own(&staged))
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
}
