use crate::paths::{directory_key, record_name};
use crate::store::{Revision, Store};
use crate::trusted_fs::TrustedDir;
use base64::Engine;
use serde::{Deserialize, Serialize};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

static NONCE_SEQUENCE: AtomicU64 = AtomicU64::new(0);

pub struct CreatedRevision {
    pub number: u64,
    pub backup_only_fallback: bool,
    pub mirror_warning: Option<String>,
}

pub enum IdeRevisionResult {
    Created(CreatedRevision),
    Replayed(CreatedRevision),
    Conflict,
}

pub enum IdeNoopResult {
    Recorded,
    Replayed,
    Conflict,
}

pub enum DurableRestoreResult {
    Completed { revision: u64, recovered: bool },
    Conflict,
}

#[derive(Clone, Copy, Default, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
enum RestoreState {
    #[default]
    Reserved,
    DriftPublished,
    LiveReplaced,
    RestorePublished,
    Committed,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct RestoreOperation {
    version: u8,
    binding: String,
    path: PathBuf,
    target_revision: u64,
    original: Vec<u8>,
    target: Vec<u8>,
    drift_revision: Option<u64>,
    restore_revision: Option<u64>,
    state: RestoreState,
}

#[derive(Clone, Copy, Default, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
enum IdePublicationState {
    #[default]
    Reserved,
    Publishing,
    Committed,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct IdePublication {
    version: u8,
    fingerprint: String,
    key: String,
    leaf: String,
    number: u64,
    created: bool,
    #[serde(default)]
    epoch: u64,
    path: PathBuf,
    editor: String,
    has_diff: bool,
    #[serde(default)]
    has_actor: bool,
    #[serde(default)]
    state: IdePublicationState,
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
    let repository = Repository::open(store.config())?;
    let _lock = repository.lock()?;
    let name = record_name(&revision.key, &revision.leaf, revision.number, 't');
    repository.tags.write_replace(
        &name,
        &staging_name("tag"),
        format!("{text}\n").as_bytes(),
        0o600,
    )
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
    let generated = generate_diff(path, baseline, represented);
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
    let number = allocate_and_publish(store.config(), &prepared)?;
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

pub fn create_ide_revision(
    store: &Store,
    path: &Path,
    editor: &str,
    save_identity: &str,
    fingerprint: &str,
    baseline: &[u8],
    represented: &[u8],
) -> io::Result<IdeRevisionResult> {
    let directory = path.parent().unwrap_or(Path::new("/"));
    let leaf = path
        .file_name()
        .and_then(|value| value.to_str())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "invalid file name"))?;
    let key = directory_key(directory);
    let generated = generate_diff(path, baseline, represented);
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
    let repository = Repository::open(store.config())?;
    let _lock = repository.lock()?;
    let identity_name = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(save_identity);
    let existing = match repository.ide_publications.read_file(&identity_name) {
        Ok(bytes) => Some(parse_ide_publication(&bytes)?),
        Err(error) if error.kind() == io::ErrorKind::NotFound => None,
        Err(error) => return Err(error),
    };
    let (mut publication, replayed) = if let Some(publication) = existing {
        if publication.fingerprint != fingerprint
            || publication.key != key
            || publication.leaf != leaf
            || publication.path != path
            || publication.editor != editor
            || !publication.created
        {
            return Ok(IdeRevisionResult::Conflict);
        }
        (publication, true)
    } else {
        ide_stage_checkpoint("before-reservation")?;
        let (number, epoch) = repository.reserve_legacy_revision_number(
            &key,
            leaf,
            path,
            &identity_name,
            prepared.epoch,
        )?;
        ide_stage_checkpoint("after-legacy-reservation")?;
        let publication = IdePublication {
            version: 1,
            fingerprint: fingerprint.to_owned(),
            key: key.clone(),
            leaf: leaf.to_owned(),
            number,
            created: true,
            epoch,
            path: path.to_owned(),
            editor: editor.to_owned(),
            has_diff: prepared.payload.diff.is_some(),
            has_actor: repository.actor != repository.history_owner,
            state: IdePublicationState::Reserved,
        };
        repository.ide_publications.write_noreplace(
            &identity_name,
            &staging_name("ide-publication"),
            &serde_json::to_vec(&publication).map_err(io::Error::other)?,
            0o600,
        )?;
        ide_stage_checkpoint("after-reservation")?;
        (publication, false)
    };
    repository.ensure_legacy_revision_guard(&mut publication, &identity_name, prepared.epoch)?;
    repository.write_ide_publication(&identity_name, &publication)?;
    if !repository.revision_complete(&publication)? {
        ide_before_publication_checkpoint()?;
        repository.remove_partial_revision(&publication)?;
        publication.state = IdePublicationState::Publishing;
        repository.write_ide_publication(&identity_name, &publication)?;
        ide_stage_checkpoint("after-publishing")?;
        repository.publish(publication.number, &prepared, true)?;
        if !repository.revision_complete(&publication)? {
            return Err(io::Error::other(
                "IDE revision publication did not produce a complete revision",
            ));
        }
    }
    ide_stage_checkpoint("after-revision")?;
    if publication.state != IdePublicationState::Committed {
        publication.state = IdePublicationState::Committed;
        repository.write_ide_publication(&identity_name, &publication)?;
    }
    ide_stage_checkpoint("after-committed")?;
    let created = CreatedRevision {
        number: publication.number,
        backup_only_fallback: fallback,
        mirror_warning: None,
    };
    Ok(if replayed {
        IdeRevisionResult::Replayed(created)
    } else {
        IdeRevisionResult::Created(created)
    })
}

fn ide_stage_checkpoint(stage: &str) -> io::Result<()> {
    #[cfg(debug_assertions)]
    if std::env::var_os("BEDIT_TESTING").as_deref() == Some(std::ffi::OsStr::new("1")) {
        if std::env::var("BEDIT_TEST_IDE_FAIL_STAGE").as_deref() == Ok(stage) {
            return Err(io::Error::other(format!(
                "injected IDE publication failure at {stage}"
            )));
        }
        if std::env::var("BEDIT_TEST_IDE_STAGE").as_deref() == Ok(stage) {
            if let (Some(marker), Some(release)) = (
                std::env::var_os("BEDIT_TEST_IDE_STAGE_MARKER"),
                std::env::var_os("BEDIT_TEST_IDE_STAGE_CONTINUE"),
            ) {
                fs::write(&marker, format!("{stage}\n"))?;
                while !Path::new(&release).exists() {
                    std::thread::yield_now();
                }
            }
        }
    }
    let _ = stage;
    Ok(())
}

fn ide_before_publication_checkpoint() -> io::Result<()> {
    #[cfg(debug_assertions)]
    if std::env::var_os("BEDIT_TESTING").as_deref() == Some(std::ffi::OsStr::new("1")) {
        if let (Some(marker), Some(release)) = (
            std::env::var_os("BEDIT_TEST_IDE_BEFORE_PUBLICATION_MARKER"),
            std::env::var_os("BEDIT_TEST_IDE_BEFORE_PUBLICATION_CONTINUE"),
        ) {
            fs::write(&marker, b"reserved\n")?;
            while !Path::new(&release).exists() {
                std::thread::yield_now();
            }
        }
    }
    Ok(())
}

fn parse_ide_publication(bytes: &[u8]) -> io::Result<IdePublication> {
    let publication: IdePublication = serde_json::from_slice(bytes)
        .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
    if publication.version != 1
        || publication.leaf.is_empty()
        || (publication.created && publication.number == 0)
        || !publication.path.is_absolute()
        || publication.editor.is_empty()
    {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "invalid IDE publication identity record",
        ));
    }
    Ok(publication)
}

pub fn record_ide_noop(
    store: &Store,
    path: &Path,
    editor: &str,
    save_identity: &str,
    fingerprint: &str,
) -> io::Result<IdeNoopResult> {
    let directory = path.parent().unwrap_or(Path::new("/"));
    let leaf = path
        .file_name()
        .and_then(|value| value.to_str())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "invalid file name"))?;
    let key = directory_key(directory);
    let repository = Repository::open(store.config())?;
    let _lock = repository.lock()?;
    let identity_name = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(save_identity);
    match repository.ide_publications.read_file(&identity_name) {
        Ok(bytes) => {
            let publication = parse_ide_publication(&bytes)?;
            if publication.fingerprint == fingerprint
                && publication.key == key
                && publication.leaf == leaf
                && !publication.created
            {
                Ok(IdeNoopResult::Replayed)
            } else {
                Ok(IdeNoopResult::Conflict)
            }
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            let publication = IdePublication {
                version: 1,
                fingerprint: fingerprint.to_owned(),
                key,
                leaf: leaf.to_owned(),
                number: 0,
                created: false,
                epoch: 0,
                path: path.to_owned(),
                editor: editor.to_owned(),
                has_diff: false,
                has_actor: repository.actor != repository.history_owner,
                state: IdePublicationState::Committed,
            };
            repository.ide_publications.write_noreplace(
                &identity_name,
                &staging_name("ide-publication"),
                &serde_json::to_vec(&publication).map_err(io::Error::other)?,
                0o600,
            )?;
            Ok(IdeNoopResult::Recorded)
        }
        Err(error) => Err(error),
    }
}

fn allocate_and_publish(
    config: &crate::config::Config,
    prepared: &PreparedRevision<'_>,
) -> io::Result<u64> {
    let repository = Repository::open(config)?;
    let _lock = repository.lock()?;
    let number = repository.next_revision(prepared.key, prepared.leaf)?;
    repository.publish(number, prepared, false)?;
    Ok(number)
}

fn publish_mirror(
    config: &crate::config::Config,
    prepared: &PreparedRevision<'_>,
) -> io::Result<()> {
    let Some((uid, gid)) = config.ownership else {
        return allocate_and_publish(config, prepared).map(|_| ());
    };
    config.validate_repository_topology()?;
    #[cfg(not(target_os = "linux"))]
    {
        let _ = (uid, gid, prepared);
        Err(io::Error::new(
            io::ErrorKind::Unsupported,
            "secure privileged user-history mirroring is currently supported only on Linux; use root_only",
        ))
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
    fn acquire(root: &TrustedDir) -> io::Result<Self> {
        let file = root.open_or_create_regular(".bedit-publication.lock", 0o600)?;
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
    let parent_path = path.parent().unwrap_or(Path::new("/"));
    let leaf = path
        .file_name()
        .and_then(|name| name.to_str())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "invalid live file name"))?;
    let parent = TrustedDir::open_absolute(parent_path)?;
    let permissions = parent.open_regular(leaf, false)?.metadata()?.permissions();
    parent.write_replace(
        leaf,
        &staging_name("restore"),
        data,
        permissions.mode() & 0o7777,
    )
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

/// Performs the normal rendered restore semantics with durable IDE operation
/// identity. The journal is additive metadata; ordinary CLI restore remains
/// on `restore_revision` and is unchanged.
pub fn restore_ide_revision(
    store: &Store,
    revision: &Revision,
    client: &str,
    operation_id: &str,
    expected_live: &[u8],
) -> io::Result<DurableRestoreResult> {
    if operation_id.is_empty() || operation_id.len() > 128 {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "restore operation id must contain 1 to 128 UTF-8 bytes",
        ));
    }
    let path = &revision.access.path;
    let target = store.render(revision)?;
    let binding = serde_json::to_string(&serde_json::json!({
        "client": client,
        "path": path,
        "revision": revision.number,
        "expected": base64::engine::general_purpose::STANDARD.encode(expected_live),
    }))
    .map_err(io::Error::other)?;
    let identity = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .encode(format!("{client}\0{operation_id}"));
    restore_checkpoint("before-restore-reservation")?;
    let mut operation = {
        let repository = Repository::open(store.config())?;
        let _lock = repository.lock()?;
        match repository.ide_restores.read_file(&identity) {
            Ok(bytes) => {
                let existing = parse_restore_operation(&bytes)?;
                if existing.version != 2 || existing.binding != binding {
                    return Ok(DurableRestoreResult::Conflict);
                }
                validate_restore_operation(
                    store,
                    revision,
                    client,
                    operation_id,
                    expected_live,
                    &target,
                    &existing,
                )?;
                existing
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                let live = fs::read(path)?;
                if live != expected_live {
                    return Ok(DurableRestoreResult::Conflict);
                }
                let operation = RestoreOperation {
                    version: 2,
                    binding,
                    path: path.clone(),
                    target_revision: revision.number,
                    original: live,
                    target,
                    drift_revision: None,
                    restore_revision: None,
                    state: RestoreState::Reserved,
                };
                repository.ide_restores.write_noreplace(
                    &identity,
                    &staging_name("ide-restore"),
                    &serde_json::to_vec(&operation).map_err(io::Error::other)?,
                    0o600,
                )?;
                operation
            }
            Err(error) => return Err(error),
        }
    };
    restore_checkpoint("after-restore-reservation")?;
    let recovered = operation.state != RestoreState::Reserved;

    if operation.state == RestoreState::Reserved {
        restore_checkpoint("before-live-drift-publication")?;
        let represented = latest_rendered(store, path)?;
        if represented != operation.original {
            let durable_identity = format!("{client}\0restore\0{operation_id}\0drift");
            let fingerprint = format!("drift\0{}", operation.binding);
            match create_ide_revision(
                store,
                path,
                "sync",
                &durable_identity,
                &fingerprint,
                &represented,
                &operation.original,
            )? {
                IdeRevisionResult::Created(created) | IdeRevisionResult::Replayed(created) => {
                    operation.drift_revision = Some(created.number)
                }
                IdeRevisionResult::Conflict => return Ok(DurableRestoreResult::Conflict),
            }
        }
        restore_checkpoint("after-live-drift-publication")?;
        operation.state = RestoreState::DriftPublished;
        write_restore_operation(store, &identity, &operation)?;
    }

    if operation.state == RestoreState::DriftPublished {
        restore_checkpoint("before-live-file-replacement")?;
        match fs::read(path) {
            Ok(live) if live == operation.original => {
                replace_live(path, &operation.target)?;
                restore_checkpoint("after-live-file-replacement")?;
            }
            Ok(live) if live == operation.target => {
                // Recovery after the atomic replacement but before its journal update.
            }
            Ok(_) | Err(_) => return Ok(DurableRestoreResult::Conflict),
        }
        operation.state = RestoreState::LiveReplaced;
        write_restore_operation(store, &identity, &operation)?;
    }

    if operation.state == RestoreState::LiveReplaced {
        if fs::read(path)? != operation.target {
            return Ok(DurableRestoreResult::Conflict);
        }
        restore_checkpoint("before-restore-revision-publication")?;
        let durable_identity = format!("{client}\0restore\0{operation_id}\0restore");
        let fingerprint = format!("restore\0{}", operation.binding);
        match create_ide_revision(
            store,
            path,
            &format!("{client}-restore"),
            &durable_identity,
            &fingerprint,
            &operation.original,
            &operation.target,
        )? {
            IdeRevisionResult::Created(created) | IdeRevisionResult::Replayed(created) => {
                operation.restore_revision = Some(created.number)
            }
            IdeRevisionResult::Conflict => return Ok(DurableRestoreResult::Conflict),
        }
        restore_checkpoint("after-restore-revision-publication")?;
        operation.state = RestoreState::RestorePublished;
        write_restore_operation(store, &identity, &operation)?;
    }

    if operation.state == RestoreState::RestorePublished {
        if fs::read(path)? != operation.target || operation.restore_revision.is_none() {
            return Ok(DurableRestoreResult::Conflict);
        }
        operation.state = RestoreState::Committed;
        write_restore_operation(store, &identity, &operation)?;
    }
    if operation.state == RestoreState::Committed
        && (fs::read(path)? != operation.target || operation.restore_revision.is_none())
    {
        return Ok(DurableRestoreResult::Conflict);
    }
    restore_checkpoint("after-restore-committed")?;
    Ok(DurableRestoreResult::Completed {
        revision: operation
            .restore_revision
            .expect("committed restore revision"),
        recovered,
    })
}

const MAX_RESTORE_JOURNAL_BYTES: usize = 256 * 1024 * 1024;
const MAX_RESTORE_CONTENT_BYTES: usize = 128 * 1024 * 1024;
const MAX_RESTORE_BINDING_BYTES: usize = 192 * 1024 * 1024;
const MAX_RESTORE_PATH_BYTES: usize = 4096;

fn parse_restore_operation(bytes: &[u8]) -> io::Result<RestoreOperation> {
    if bytes.len() > MAX_RESTORE_JOURNAL_BYTES {
        return Err(invalid_restore("restore journal record is oversized"));
    }
    let operation: RestoreOperation = serde_json::from_slice(bytes)
        .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
    if operation.version != 2
        || operation.binding.is_empty()
        || operation.binding.len() > MAX_RESTORE_BINDING_BYTES
        || operation.original.len() > MAX_RESTORE_CONTENT_BYTES
        || operation.target.len() > MAX_RESTORE_CONTENT_BYTES
        || operation.target_revision == 0
        || !valid_restore_path(&operation.path)
    {
        return Err(invalid_restore("invalid restore journal record"));
    }
    Ok(operation)
}

fn valid_restore_path(path: &Path) -> bool {
    use std::path::Component;
    path.is_absolute()
        && path.as_os_str().as_encoded_bytes().len() <= MAX_RESTORE_PATH_BYTES
        && path
            .components()
            .all(|part| matches!(part, Component::RootDir | Component::Normal(_)))
}

fn invalid_restore(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

fn validate_restore_operation(
    store: &Store,
    selected: &Revision,
    client: &str,
    operation_id: &str,
    expected_live: &[u8],
    target: &[u8],
    operation: &RestoreOperation,
) -> io::Result<()> {
    if operation.path != selected.access.path
        || operation.target_revision != selected.number
        || operation.original != expected_live
        || operation.target != target
    {
        return Err(invalid_restore(
            "restore journal immutable data conflicts with the request or target revision",
        ));
    }
    validate_restore_revision(store, selected.number, &operation.path, None, Some(target))?;

    match operation.state {
        RestoreState::Reserved => {
            if operation.drift_revision.is_some() || operation.restore_revision.is_some() {
                return Err(invalid_restore(
                    "reserved restore has published revision references",
                ));
            }
        }
        RestoreState::DriftPublished | RestoreState::LiveReplaced => {
            if operation.restore_revision.is_some() {
                return Err(invalid_restore("restore journal state is inconsistent"));
            }
        }
        RestoreState::RestorePublished | RestoreState::Committed => {
            if operation.restore_revision.is_none() {
                return Err(invalid_restore("restore journal state is inconsistent"));
            }
        }
    }

    if let Some(number) = operation.drift_revision {
        validate_restore_revision(
            store,
            number,
            &operation.path,
            Some("sync"),
            Some(&operation.original),
        )?;
        validate_restore_publication(
            store,
            &format!("{client}\0restore\0{operation_id}\0drift"),
            number,
            &operation.path,
            "sync",
        )?;
    }
    if let Some(number) = operation.restore_revision {
        validate_restore_revision(
            store,
            number,
            &operation.path,
            Some(&format!("{client}-restore")),
            Some(&operation.target),
        )?;
        validate_restore_publication(
            store,
            &format!("{client}\0restore\0{operation_id}\0restore"),
            number,
            &operation.path,
            &format!("{client}-restore"),
        )?;
    }
    Ok(())
}

fn validate_restore_publication(
    store: &Store,
    durable_identity: &str,
    number: u64,
    path: &Path,
    editor: &str,
) -> io::Result<()> {
    let repository = Repository::open(store.config())?;
    let identity = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(durable_identity);
    let bytes = repository
        .ide_publications
        .read_file(&identity)
        .map_err(|_| invalid_restore("restore publication identity is missing"))?;
    let publication = parse_ide_publication(&bytes)?;
    if !publication.created
        || publication.number != number
        || publication.path != path
        || publication.editor != editor
    {
        return Err(invalid_restore(
            "restore publication identity conflicts with the journal",
        ));
    }
    Ok(())
}

fn validate_restore_revision(
    store: &Store,
    number: u64,
    path: &Path,
    editor: Option<&str>,
    rendered: Option<&[u8]>,
) -> io::Result<()> {
    let revision = store
        .revisions()?
        .into_iter()
        .find(|candidate| candidate.number == number && candidate.access.path == path)
        .ok_or_else(|| invalid_restore("restore journal references a missing revision"))?;
    if editor.is_some_and(|expected| revision.access.editor != expected)
        || rendered.is_some_and(|expected| {
            store
                .render(&revision)
                .map_or(true, |actual| actual != expected)
        })
    {
        return Err(invalid_restore(
            "restore journal revision metadata or content is inconsistent",
        ));
    }
    Ok(())
}

fn latest_rendered(store: &Store, path: &Path) -> io::Result<Vec<u8>> {
    let latest = store
        .revisions()?
        .into_iter()
        .filter(|candidate| candidate.access.path == path)
        .max_by_key(|candidate| candidate.number)
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "revision not found"))?;
    store.render(&latest)
}

fn write_restore_operation(
    store: &Store,
    identity: &str,
    operation: &RestoreOperation,
) -> io::Result<()> {
    let repository = Repository::open(store.config())?;
    let _lock = repository.lock()?;
    repository.ide_restores.write_replace(
        identity,
        &staging_name("ide-restore-state"),
        &serde_json::to_vec(operation).map_err(io::Error::other)?,
        0o600,
    )
}

fn restore_checkpoint(stage: &str) -> io::Result<()> {
    #[cfg(debug_assertions)]
    if std::env::var_os("BEDIT_TESTING").as_deref() == Some(std::ffi::OsStr::new("1"))
        && std::env::var("BEDIT_TEST_RESTORE_FAIL_STAGE").as_deref() == Ok(stage)
    {
        return Err(io::Error::other(format!(
            "injected restore failure at {stage}"
        )));
    }
    let _ = stage;
    Ok(())
}

struct Repository {
    root: TrustedDir,
    access: TrustedDir,
    backups: TrustedDir,
    edits: TrustedDir,
    dirs: TrustedDir,
    tags: TrustedDir,
    actors: TrustedDir,
    ide_publications: TrustedDir,
    ide_restores: TrustedDir,
    paths: RepositoryPaths,
    actor: String,
    history_owner: String,
}

struct RepositoryPaths {
    access: PathBuf,
    backups: PathBuf,
    edits: PathBuf,
}

impl Repository {
    fn open(config: &crate::config::Config) -> io::Result<Self> {
        let root = TrustedDir::open_or_create_absolute(&config.root, 0o700)?;
        let access = child_for_config(&root, &config.root, &config.access)?;
        let backups = child_for_config(&root, &config.root, &config.backups)?;
        let edits = child_for_config(&root, &config.root, &config.edits)?;
        let dirs = child_for_config(&root, &config.root, &config.dirs)?;
        let tags = child_for_config(&root, &config.root, &config.tags)?;
        let actors = child_for_config(&root, &config.root, &config.actors)?;
        let ide_publications = root.child_dir_create("ide-publications", 0o700)?;
        let ide_restores = root.child_dir_create("ide-restores", 0o700)?;
        let repository = Self {
            root,
            access,
            backups,
            edits,
            dirs,
            tags,
            actors,
            ide_publications,
            ide_restores,
            paths: RepositoryPaths {
                access: config.access.clone(),
                backups: config.backups.clone(),
                edits: config.edits.clone(),
            },
            actor: config.actor.clone(),
            history_owner: config.history_owner.clone(),
        };
        repository_open_checkpoint(&config.root)?;
        Ok(repository)
    }

    fn lock(&self) -> io::Result<RepositoryLock> {
        RepositoryLock::acquire(&self.root)
    }

    fn reservation_editor(identity_name: &str) -> String {
        format!("bedit-ide-reserved:{identity_name}")
    }

    fn reserve_legacy_revision_number(
        &self,
        key: &str,
        leaf: &str,
        path: &Path,
        identity_name: &str,
        epoch: u64,
    ) -> io::Result<(u64, u64)> {
        let reservation_editor = Self::reservation_editor(identity_name);
        let mut found = None;
        for name in self.access.entries()? {
            let Some(name) = name.to_str() else { continue };
            let Some((candidate_key, candidate_leaf, number)) =
                crate::paths::parse_record_name(name, 'a')
            else {
                continue;
            };
            if candidate_key != key || candidate_leaf != leaf {
                continue;
            }
            let access = crate::store::parse_access_bytes(&self.access.read_file(name)?)?;
            if access.path == path
                && access.editor == reservation_editor
                && found.replace((number, access.epoch)).is_some()
            {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "multiple legacy IDE allocation guards exist for one identity",
                ));
            }
        }
        if let Some(reservation) = found {
            return Ok(reservation);
        }
        let number = self.next_revision(key, leaf)?;
        let name = record_name(key, leaf, number, 'a');
        let stamp = timestamp(epoch);
        self.access.write_noreplace(
            &name,
            &staging_name("ide-legacy-reservation"),
            format!(
                "{epoch}\t{stamp}\t{}\t{reservation_editor}\n",
                path.display()
            )
            .as_bytes(),
            0o600,
        )?;
        Ok((number, epoch))
    }

    fn ensure_legacy_revision_guard(
        &self,
        publication: &mut IdePublication,
        identity_name: &str,
        fallback_epoch: u64,
    ) -> io::Result<()> {
        let name = record_name(&publication.key, &publication.leaf, publication.number, 'a');
        let reservation_editor = Self::reservation_editor(identity_name);
        let needs_write = match self.access.read_file(&name) {
            Ok(bytes) => {
                let access = crate::store::parse_access_bytes(&bytes)?;
                if access.path != publication.path
                    || (access.editor != reservation_editor && access.editor != publication.editor)
                {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "legacy allocation guard conflicts with another revision",
                    ));
                }
                if publication.epoch == 0 {
                    publication.epoch = access.epoch;
                }
                if access.editor == publication.editor && access.epoch != publication.epoch {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "legacy allocation guard epoch conflicts with another revision",
                    ));
                }
                access.editor == reservation_editor
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {
                if publication.epoch == 0 {
                    publication.epoch = fallback_epoch;
                }
                true
            }
            Err(error) => return Err(error),
        };
        if !needs_write {
            return Ok(());
        }
        let stamp = timestamp(publication.epoch);
        self.access.write_replace(
            &name,
            &staging_name("ide-legacy-guard"),
            format!(
                "{}\t{stamp}\t{}\t{}\n",
                publication.epoch,
                publication.path.display(),
                publication.editor
            )
            .as_bytes(),
            0o600,
        )
    }

    fn next_revision(&self, key: &str, leaf: &str) -> io::Result<u64> {
        let mut maximum = 0;
        for name in self.access.entries()? {
            let Some(name) = name.to_str() else { continue };
            let Some((candidate_key, candidate_leaf, number)) =
                crate::paths::parse_record_name(name, 'a')
            else {
                continue;
            };
            // Enumeration validates every recognized allocation record while
            // the lock is held, even when it belongs to another file.
            let bytes = self.access.read_file(name)?;
            let _ = crate::store::parse_access_bytes(&bytes)?;
            if candidate_key == key && candidate_leaf == leaf {
                maximum = maximum.max(number);
            }
        }
        for name in self.ide_publications.entries()? {
            let Some(name) = name.to_str() else { continue };
            let publication = parse_ide_publication(&self.ide_publications.read_file(name)?)?;
            if publication.created && publication.key == key && publication.leaf == leaf {
                maximum = maximum.max(publication.number);
            }
        }
        maximum
            .checked_add(1)
            .ok_or_else(|| io::Error::other("revision number overflow"))
    }

    fn revision_complete(&self, publication: &IdePublication) -> io::Result<bool> {
        let access_name = record_name(&publication.key, &publication.leaf, publication.number, 'a');
        match self.access.read_file(&access_name) {
            Ok(bytes) => {
                let access = crate::store::parse_access_bytes(&bytes)?;
                if access.path != publication.path || access.editor != publication.editor {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "IDE publication access record does not match its reservation",
                    ));
                }
                let backup_name =
                    record_name(&publication.key, &publication.leaf, publication.number, 'b');
                match self.backups.read_file(&backup_name) {
                    Ok(_) => {}
                    Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(false),
                    Err(error) => return Err(error),
                }
                if publication.has_diff {
                    let diff_name =
                        record_name(&publication.key, &publication.leaf, publication.number, 'd');
                    match self.edits.read_file(&diff_name) {
                        Ok(_) => {}
                        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(false),
                        Err(error) => return Err(error),
                    }
                }
                if publication.has_actor {
                    let actor_name =
                        record_name(&publication.key, &publication.leaf, publication.number, 'u');
                    match self.actors.read_file(&actor_name) {
                        Ok(bytes) if bytes == format!("{}\n", self.actor).as_bytes() => {}
                        Ok(_) => {
                            return Err(io::Error::new(
                                io::ErrorKind::InvalidData,
                                "IDE publication actor record does not match runtime identity",
                            ))
                        }
                        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(false),
                        Err(error) => return Err(error),
                    }
                }
                let branch = match self.dirs.child_dir(&publication.key) {
                    Ok(branch) => branch,
                    Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(false),
                    Err(error) => return Err(error),
                };
                let expected_branch = format!(
                    "{}\n",
                    publication
                        .path
                        .parent()
                        .unwrap_or(Path::new("/"))
                        .display()
                );
                match branch.read_file(".branch") {
                    Ok(bytes) if bytes == expected_branch.as_bytes() => {}
                    Ok(_) => {
                        return Err(io::Error::new(
                            io::ErrorKind::InvalidData,
                            "IDE publication branch record has unexpected content",
                        ))
                    }
                    Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(false),
                    Err(error) => return Err(error),
                }
                let kinds: &[char] = if publication.has_diff {
                    &['a', 'b', 'd']
                } else {
                    &['a', 'b']
                };
                for kind in kinds {
                    let link =
                        format!("{}::_::{}::_::{kind}", publication.leaf, publication.number);
                    let expected = match kind {
                        'a' => self.paths.access.join(record_name(
                            &publication.key,
                            &publication.leaf,
                            publication.number,
                            'a',
                        )),
                        'b' => self.paths.backups.join(record_name(
                            &publication.key,
                            &publication.leaf,
                            publication.number,
                            'b',
                        )),
                        'd' => self.paths.edits.join(record_name(
                            &publication.key,
                            &publication.leaf,
                            publication.number,
                            'd',
                        )),
                        _ => unreachable!(),
                    };
                    match branch.read_link(&link) {
                        Ok(target) if target == expected => {}
                        Ok(_) => {
                            return Err(io::Error::new(
                                io::ErrorKind::InvalidData,
                                "IDE publication index link has an unexpected target",
                            ))
                        }
                        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(false),
                        Err(error) => return Err(error),
                    }
                }
                Ok(true)
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(false),
            Err(error) => Err(error),
        }
    }

    fn write_ide_publication(
        &self,
        identity_name: &str,
        publication: &IdePublication,
    ) -> io::Result<()> {
        self.ide_publications.write_replace(
            identity_name,
            &staging_name("ide-publication-state"),
            &serde_json::to_vec(publication).map_err(io::Error::other)?,
            0o600,
        )
    }

    fn remove_partial_revision(&self, publication: &IdePublication) -> io::Result<()> {
        let branch = self.dirs.child_dir_create(&publication.key, 0o700)?;
        for (directory, kind) in [
            (&self.backups, 'b'),
            (&self.edits, 'd'),
            (&self.actors, 'u'),
        ] {
            let name = record_name(
                &publication.key,
                &publication.leaf,
                publication.number,
                kind,
            );
            match directory.unlink_file(&name) {
                Ok(()) => {}
                Err(error) if error.kind() == io::ErrorKind::NotFound => {}
                Err(error) => return Err(error),
            }
        }
        for kind in ['a', 'b', 'd'] {
            let name = format!("{}::_::{}::_::{kind}", publication.leaf, publication.number);
            match branch.unlink_file(&name) {
                Ok(()) => {}
                Err(error) if error.kind() == io::ErrorKind::NotFound => {}
                Err(error) => return Err(error),
            }
        }
        Ok(())
    }

    fn publish(
        &self,
        number: u64,
        prepared: &PreparedRevision<'_>,
        ide_faults: bool,
    ) -> io::Result<()> {
        let PreparedRevision {
            full,
            key,
            leaf,
            editor,
            epoch,
            payload,
        } = prepared;
        let branch = self.dirs.child_dir_create(key, 0o700)?;
        branch.write_replace(
            ".branch",
            &staging_name("branch"),
            format!("{}\n", full.parent().unwrap().display()).as_bytes(),
            0o600,
        )?;

        let backup_name = record_name(key, leaf, number, 'b');
        let diff_name = record_name(key, leaf, number, 'd');
        let access_name = record_name(key, leaf, number, 'a');
        let actor_name = record_name(key, leaf, number, 'u');
        let mut created: Vec<(&TrustedDir, String)> = Vec::new();
        let result = (|| {
            if ide_faults {
                if let Some(bytes) = payload.diff {
                    self.edits
                        .write_noreplace(&diff_name, &staging_name("diff"), bytes, 0o600)?;
                    created.push((&self.edits, diff_name.clone()));
                    ide_stage_checkpoint("after-diff")?;
                }
                if self.actor != self.history_owner {
                    self.actors.write_noreplace(
                        &actor_name,
                        &staging_name("actor"),
                        format!("{}\n", self.actor).as_bytes(),
                        0o600,
                    )?;
                    created.push((&self.actors, actor_name.clone()));
                    ide_stage_checkpoint("after-actor")?;
                }
                self.backups.write_noreplace(
                    &backup_name,
                    &staging_name("backup"),
                    payload.backup,
                    0o600,
                )?;
                created.push((&self.backups, backup_name.clone()));
                ide_stage_checkpoint("after-backup")?;
                ide_stage_checkpoint("after-access")?;
            } else {
                self.backups.write_noreplace(
                    &backup_name,
                    &staging_name("backup"),
                    payload.backup,
                    0o600,
                )?;
                created.push((&self.backups, backup_name.clone()));
                if let Some(bytes) = payload.diff {
                    self.edits
                        .write_noreplace(&diff_name, &staging_name("diff"), bytes, 0o600)?;
                    created.push((&self.edits, diff_name.clone()));
                }
                let stamp = timestamp(*epoch);
                self.access.write_noreplace(
                    &access_name,
                    &staging_name("access"),
                    format!("{epoch}\t{stamp}\t{}\t{editor}\n", full.display()).as_bytes(),
                    0o600,
                )?;
                created.push((&self.access, access_name.clone()));
                if self.actor != self.history_owner {
                    self.actors.write_noreplace(
                        &actor_name,
                        &staging_name("actor"),
                        format!("{}\n", self.actor).as_bytes(),
                        0o600,
                    )?;
                    created.push((&self.actors, actor_name.clone()));
                }
            }
            publish_index_link(
                &branch,
                leaf,
                number,
                'b',
                &self.paths.backups.join(&backup_name),
            )?;
            if ide_faults {
                ide_stage_checkpoint("after-link-backup")?;
            }
            if payload.diff.is_some() {
                publish_index_link(
                    &branch,
                    leaf,
                    number,
                    'd',
                    &self.paths.edits.join(&diff_name),
                )?;
                if ide_faults {
                    ide_stage_checkpoint("after-link-diff")?;
                }
            }
            publish_index_link(
                &branch,
                leaf,
                number,
                'a',
                &self.paths.access.join(&access_name),
            )?;
            if ide_faults {
                ide_stage_checkpoint("after-link-access")?;
            }
            Ok(())
        })();
        if result.is_err() {
            for (directory, name) in created.into_iter().rev() {
                let _ = directory.unlink_file(&name);
            }
            for kind in ['a', 'b', 'd'] {
                let _ = branch.unlink_file(&format!("{leaf}::_::{number}::_::{kind}"));
            }
        }
        result
    }
}

fn child_for_config(root: &TrustedDir, root_path: &Path, child: &Path) -> io::Result<TrustedDir> {
    let relative = child.strip_prefix(root_path).map_err(|_| {
        io::Error::new(
            io::ErrorKind::InvalidInput,
            format!("repository child escapes trusted root: {}", child.display()),
        )
    })?;
    let mut components = relative.components();
    let name = components
        .next()
        .and_then(|value| value.as_os_str().to_str())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "invalid repository child"))?;
    if components.next().is_some() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "repository record directories must be direct children of the trusted root",
        ));
    }
    root.child_dir_create(name, 0o700)
}

fn publish_index_link(
    branch: &TrustedDir,
    leaf: &str,
    number: u64,
    kind: char,
    target: &Path,
) -> io::Result<()> {
    branch.symlink_noreplace(&format!("{leaf}::_::{number}::_::{kind}"), target)
}

fn generate_diff(path: &Path, baseline: &[u8], represented: &[u8]) -> io::Result<Vec<u8>> {
    let scratch = std::env::temp_dir();
    let left = scratch.join(format!(
        ".rust-write-left-{}-{}",
        std::process::id(),
        nonce()
    ));
    let right = scratch.join(format!(
        ".rust-write-right-{}-{}",
        std::process::id(),
        nonce()
    ));
    let write_scratch = |path: &Path, bytes: &[u8]| -> io::Result<()> {
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .custom_flags(libc::O_CLOEXEC | libc::O_NOFOLLOW)
            .open(path)?;
        file.write_all(bytes)
    };
    write_scratch(&left, baseline)?;
    if let Err(error) = write_scratch(&right, represented) {
        let _ = fs::remove_file(&left);
        return Err(error);
    }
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
                if let Some(start) = text.find("\n+++ ").map(|value| value + 1) {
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

fn staging_name(kind: &str) -> String {
    #[cfg(debug_assertions)]
    if std::env::var_os("BEDIT_TESTING").as_deref() == Some(std::ffi::OsStr::new("1"))
        && std::env::var("BEDIT_TEST_STAGING_KIND").as_deref() == Ok(kind)
    {
        if let Ok(name) = std::env::var("BEDIT_TEST_STAGING_NAME") {
            if !name.is_empty() && !matches!(name.as_str(), "." | "..") && !name.contains('/') {
                return name;
            }
        }
    }
    format!(".bedit-{kind}-{}-{}", std::process::id(), nonce())
}

fn repository_open_checkpoint(_root: &Path) -> io::Result<()> {
    #[cfg(debug_assertions)]
    if std::env::var_os("BEDIT_TESTING").as_deref() == Some(std::ffi::OsStr::new("1")) {
        if std::env::var_os("BEDIT_TEST_REPOSITORY_OPEN_MATCH").as_deref()
            != Some(_root.as_os_str())
        {
            return Ok(());
        }
        if let (Some(marker), Some(release)) = (
            std::env::var_os("BEDIT_TEST_REPOSITORY_OPEN_MARKER"),
            std::env::var_os("BEDIT_TEST_REPOSITORY_OPEN_CONTINUE"),
        ) {
            fs::write(&marker, b"opened\n")?;
            while !Path::new(&release).exists() {
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
        }
    }
    Ok(())
}

fn timestamp(epoch: u64) -> String {
    let mut command = Command::new("date");
    command.arg("-u");
    #[cfg(target_os = "linux")]
    command.args(["-d", &format!("@{epoch}")]);
    #[cfg(target_os = "macos")]
    command.args(["-r", &epoch.to_string()]);
    command
        .arg("+%Y-%m-%d %H:%M:%S +0000")
        .output()
        .ok()
        .filter(|v| v.status.success())
        .map(|v| String::from_utf8_lossy(&v.stdout).trim().to_owned())
        .unwrap_or_default()
}

fn nonce() -> u128 {
    let clock = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos() as u64 as u128;
    let sequence = NONCE_SEQUENCE.fetch_add(1, Ordering::Relaxed) as u128;
    (clock << 64) | sequence
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;
    use crate::paths::record_path;
    use std::collections::HashSet;
    use std::os::unix::fs::symlink;
    use std::sync::{Arc, Barrier};

    #[test]
    fn generated_diff_rewrites_headers_for_long_destination_paths() {
        let path = PathBuf::from(format!(
            "/opt/homebrew/{}/library.dylib",
            "component".repeat(32)
        ));
        let diff =
            String::from_utf8(generate_diff(&path, b"before\n", b"after\n").unwrap()).unwrap();

        assert!(diff.starts_with(&format!("--- {}@before\n", path.display())));
        assert!(diff.contains(&format!("+++ {}@saved\n", path.display())));
    }

    #[test]
    fn concurrent_scratch_nonces_are_unique() {
        const THREADS: usize = 64;
        const IDS_PER_THREAD: usize = 4_096;
        let barrier = Arc::new(Barrier::new(THREADS));
        let workers = (0..THREADS)
            .map(|_| {
                let barrier = Arc::clone(&barrier);
                std::thread::spawn(move || {
                    barrier.wait();
                    (0..IDS_PER_THREAD).map(|_| nonce()).collect::<Vec<_>>()
                })
            })
            .collect::<Vec<_>>();
        let ids = workers
            .into_iter()
            .flat_map(|worker| worker.join().unwrap())
            .collect::<Vec<_>>();
        let unique = ids.iter().copied().collect::<HashSet<_>>();
        assert_eq!(
            unique.len(),
            ids.len(),
            "concurrent scratch nonce collision"
        );
    }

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

    fn assert_concurrent_publications(writer_count: usize) {
        let base = fs::canonicalize(std::env::temp_dir())
            .unwrap()
            .join(format!(
                "bedit-concurrent-{}-{}",
                std::process::id(),
                nonce()
            ));
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/shared.txt");
        let config = Config::load(base.join("store"), &base.join("missing"), &base).unwrap();
        let mut writers = Vec::new();
        for value in 0..writer_count {
            let path = path.clone();
            let config = config.clone();
            writers.push(std::thread::spawn(move || {
                let before = format!("before-{value}\n");
                let content = format!("writer-{value}\n");
                let result = create_revision(
                    &Store::new(config),
                    &path,
                    "vi",
                    before.as_bytes(),
                    content.as_bytes(),
                );
                (value, result)
            }));
        }
        let mut allocations = Vec::new();
        for writer in writers {
            let (value, result) = writer.join().unwrap();
            let made = result.unwrap_or_else(|error| panic!("writer {value} failed: {error}"));
            assert!(
                !made.backup_only_fallback,
                "writer {value} unexpectedly published a backup-only fallback as revision {}",
                made.number
            );
            allocations.push((value, made.number));
        }
        allocations.sort_by_key(|(_, number)| *number);
        assert_eq!(
            allocations
                .iter()
                .map(|(_, number)| *number)
                .collect::<Vec<_>>(),
            (1..=writer_count as u64).collect::<Vec<_>>()
        );
        let store = Store::new(config);
        let revisions = store.revisions().unwrap();
        assert_eq!(revisions.len(), writer_count);
        assert_eq!(
            revisions
                .iter()
                .map(|revision| revision.number)
                .collect::<Vec<_>>(),
            (1..=writer_count as u64).collect::<Vec<_>>()
        );
        let mut contents = revisions
            .iter()
            .map(|revision| String::from_utf8(store.render(revision).unwrap()).unwrap())
            .collect::<Vec<_>>();
        contents.sort();
        let mut expected = (0..writer_count)
            .map(|value| format!("writer-{value}\n"))
            .collect::<Vec<_>>();
        expected.sort();
        assert_eq!(contents, expected);
        assert_eq!(
            fs::read_dir(&store.config().access).unwrap().count(),
            writer_count
        );
        assert_eq!(
            fs::read_dir(&store.config().backups).unwrap().count(),
            writer_count
        );
        assert_eq!(
            fs::read_dir(&store.config().edits).unwrap().count(),
            writer_count
        );
        assert_eq!(fs::read_dir(&store.config().actors).unwrap().count(), 0);
        for directory in [
            &store.config().root,
            &store.config().access,
            &store.config().backups,
            &store.config().edits,
        ] {
            assert!(fs::read_dir(directory).unwrap().all(|entry| {
                let name = entry.unwrap().file_name();
                !name.to_string_lossy().starts_with(".bedit-") || name == ".bedit-publication.lock"
            }));
        }
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn concurrent_writers_publish_unique_complete_revisions() {
        assert_concurrent_publications(32);
    }

    #[test]
    fn concurrent_publication_is_complete_across_writer_counts() {
        #[cfg(not(target_os = "macos"))]
        for writer_count in [2, 4, 8, 16, 64] {
            assert_concurrent_publications(writer_count);
        }
        #[cfg(target_os = "macos")]
        for writer_count in [2, 4, 8, 16, 32, 32, 64] {
            assert_concurrent_process_publications(writer_count);
        }
    }

    #[cfg(target_os = "macos")]
    fn assert_concurrent_process_publications(writer_count: usize) {
        let base = fs::canonicalize(std::env::temp_dir())
            .unwrap()
            .join(format!(
                "bedit-process-concurrent-{}-{}",
                std::process::id(),
                nonce()
            ));
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/shared.txt");
        let store_root = base.join("store");
        let executable = std::env::current_exe().unwrap();
        let workers = (0..writer_count)
            .map(|value| {
                Command::new(&executable)
                    .args([
                        "--exact",
                        "mutation::tests::concurrent_publication_process_worker",
                        "--nocapture",
                    ])
                    .env("BEDIT_PROCESS_WORKER_STORE", &store_root)
                    .env("BEDIT_PROCESS_WORKER_PATH", &path)
                    .env("BEDIT_PROCESS_WORKER_BASE", &base)
                    .env("BEDIT_PROCESS_WORKER_VALUE", value.to_string())
                    .spawn()
                    .unwrap()
            })
            .collect::<Vec<_>>();
        for mut worker in workers {
            assert!(worker.wait().unwrap().success());
        }
        let config = Config::load(store_root, &base.join("missing"), &base).unwrap();
        let store = Store::new(config);
        let revisions = store.revisions().unwrap();
        assert_eq!(revisions.len(), writer_count);
        assert_eq!(
            revisions
                .iter()
                .map(|revision| revision.number)
                .collect::<Vec<_>>(),
            (1..=writer_count as u64).collect::<Vec<_>>()
        );
        let mut contents = revisions
            .iter()
            .map(|revision| String::from_utf8(store.render(revision).unwrap()).unwrap())
            .collect::<Vec<_>>();
        contents.sort();
        let mut expected = (0..writer_count)
            .map(|value| format!("writer-{value}\n"))
            .collect::<Vec<_>>();
        expected.sort();
        assert_eq!(contents, expected);
        for directory in [
            &store.config().root,
            &store.config().access,
            &store.config().backups,
            &store.config().edits,
        ] {
            assert!(fs::read_dir(directory).unwrap().all(|entry| {
                let name = entry.unwrap().file_name();
                !name.to_string_lossy().starts_with(".bedit-") || name == ".bedit-publication.lock"
            }));
        }
        assert_eq!(
            fs::read_dir(&store.config().access).unwrap().count(),
            writer_count
        );
        assert_eq!(
            fs::read_dir(&store.config().backups).unwrap().count(),
            writer_count
        );
        assert_eq!(
            fs::read_dir(&store.config().edits).unwrap().count(),
            writer_count
        );
        fs::remove_dir_all(base).unwrap();
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn concurrent_publication_process_worker() {
        let Some(store_root) = std::env::var_os("BEDIT_PROCESS_WORKER_STORE") else {
            return;
        };
        let path = PathBuf::from(std::env::var_os("BEDIT_PROCESS_WORKER_PATH").unwrap());
        let base = PathBuf::from(std::env::var_os("BEDIT_PROCESS_WORKER_BASE").unwrap());
        let value: usize = std::env::var("BEDIT_PROCESS_WORKER_VALUE")
            .unwrap()
            .parse()
            .unwrap();
        let config = Config::load(PathBuf::from(store_root), &base.join("missing"), &base).unwrap();
        let before = format!("before-{value}\n");
        let content = format!("writer-{value}\n");
        create_revision(
            &Store::new(config),
            &path,
            "vi",
            before.as_bytes(),
            content.as_bytes(),
        )
        .unwrap();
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

    #[test]
    fn ide_publication_metadata_rejects_symlinked_directory_without_touching_victim() {
        let base = std::env::temp_dir().join(format!(
            "bedit-ide-metadata-link-{}-{}",
            std::process::id(),
            nonce()
        ));
        fs::create_dir_all(base.join("repo")).unwrap();
        fs::create_dir_all(base.join("work")).unwrap();
        fs::create_dir_all(base.join("victim")).unwrap();
        fs::write(base.join("victim/sentinel"), b"unchanged\n").unwrap();
        symlink(base.join("victim"), base.join("repo/ide-publications")).unwrap();
        let path = base.join("work/file.txt");
        fs::write(&path, b"after\n").unwrap();
        let config = Config::load(base.join("repo"), &base.join("missing"), &base).unwrap();
        assert!(create_ide_revision(
            &Store::new(config),
            &path,
            "vscode",
            "vscode\0opaque",
            "fingerprint",
            b"before\n",
            b"after\n",
        )
        .is_err());
        assert_eq!(
            fs::read(base.join("victim/sentinel")).unwrap(),
            b"unchanged\n"
        );
        assert_eq!(fs::read_dir(base.join("victim")).unwrap().count(), 1);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn ide_restore_metadata_rejects_symlinked_directory_without_touching_victim() {
        let base = std::env::temp_dir().join(format!(
            "bedit-restore-metadata-link-{}-{}",
            std::process::id(),
            nonce()
        ));
        fs::create_dir_all(base.join("work")).unwrap();
        fs::create_dir_all(base.join("victim")).unwrap();
        fs::write(base.join("victim/sentinel"), b"unchanged\n").unwrap();
        let path = base.join("work/file.txt");
        fs::write(&path, b"after\n").unwrap();
        let config = Config::load(base.join("repo"), &base.join("missing"), &base).unwrap();
        let store = Store::new(config);
        create_revision(&store, &path, "vi", b"before\n", b"after\n").unwrap();
        let revision = store.revisions().unwrap().pop().unwrap();
        fs::remove_dir(base.join("repo/ide-restores")).unwrap();
        symlink(base.join("victim"), base.join("repo/ide-restores")).unwrap();
        assert!(restore_ide_revision(&store, &revision, "vscode", "opaque", b"after\n").is_err());
        assert_eq!(
            fs::read(base.join("victim/sentinel")).unwrap(),
            b"unchanged\n"
        );
        assert_eq!(fs::read_dir(base.join("victim")).unwrap().count(), 1);
        fs::remove_dir_all(base).unwrap();
    }

    fn assert_corrupt_restore_fails_closed(case: &str) {
        let base = std::env::temp_dir().join(format!(
            "bedit-restore-corrupt-{case}-{}-{}",
            std::process::id(),
            nonce()
        ));
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/file.txt");
        fs::write(&path, b"one\n").unwrap();
        let config = Config::load(base.join("repo"), &base.join("missing"), &base).unwrap();
        let store = Store::new(config);
        create_revision(&store, &path, "vi", b"zero\n", b"one\n").unwrap();
        let selected = store.revisions().unwrap().pop().unwrap();
        fs::write(&path, b"outside\n").unwrap();
        let binding = serde_json::to_string(&serde_json::json!({
            "client": "vscode",
            "path": path,
            "revision": selected.number,
            "expected": base64::engine::general_purpose::STANDARD.encode(b"outside\n"),
        }))
        .unwrap();
        let identity = base64::engine::general_purpose::URL_SAFE_NO_PAD.encode("vscode\0op");
        let operation = RestoreOperation {
            version: 2,
            binding,
            path: path.clone(),
            target_revision: selected.number,
            original: b"outside\n".to_vec(),
            target: b"one\n".to_vec(),
            drift_revision: None,
            restore_revision: None,
            state: RestoreState::Reserved,
        };
        let journal = base.join("repo/ide-restores").join(&identity);
        fs::write(&journal, serde_json::to_vec(&operation).unwrap()).unwrap();
        let unrelated = base.join("repo/backups/unrelated");
        fs::write(&unrelated, b"sentinel\n").unwrap();

        let mut value = serde_json::to_value(&operation).unwrap();
        let object = value.as_object_mut().unwrap();
        let raw = match case {
            "truncated" => Some(b"{\"version\":2".to_vec()),
            "duplicate" => Some(
                serde_json::to_vec(&operation)
                    .unwrap()
                    .into_iter()
                    .take_while(|byte| *byte != b'}')
                    .chain(b",\"version\":2}".iter().copied())
                    .collect(),
            ),
            "invalid-version" => {
                object.insert("version".into(), 99.into());
                None
            }
            "illegal-state" => {
                object.insert("state".into(), "teleported".into());
                None
            }
            "advanced-state" => {
                object.insert("state".into(), "restore_published".into());
                None
            }
            "rewound-state" => {
                object.insert("restore_revision".into(), selected.number.into());
                None
            }
            "missing-target-revision" => {
                object.insert("target_revision".into(), 999.into());
                None
            }
            "wrong-file-path" => {
                object.insert(
                    "path".into(),
                    serde_json::to_value(base.join("work/other.txt")).unwrap(),
                );
                None
            }
            "missing-drift" => {
                object.insert("state".into(), "drift_published".into());
                object.insert("drift_revision".into(), 999.into());
                None
            }
            "wrong-drift" => {
                object.insert("state".into(), "drift_published".into());
                object.insert("drift_revision".into(), selected.number.into());
                None
            }
            "missing-restore" => {
                object.insert("state".into(), "restore_published".into());
                object.insert("restore_revision".into(), 999.into());
                None
            }
            "wrong-restore" => {
                object.insert("state".into(), "restore_published".into());
                object.insert("restore_revision".into(), selected.number.into());
                None
            }
            "original-content" => {
                object.insert("original".into(), serde_json::json!([1, 2, 3]));
                None
            }
            "target-content" => {
                object.insert("target".into(), serde_json::json!([1, 2, 3]));
                None
            }
            "malformed-path" => {
                object.insert("path".into(), "/tmp/../victim".into());
                None
            }
            "oversized-path" => {
                object.insert("path".into(), format!("/{}", "x".repeat(4097)).into());
                None
            }
            "unknown-field" => {
                object.insert("artifact_name".into(), "unrelated".into());
                None
            }
            "removed-derived-field" => {
                object.insert("represented".into(), serde_json::json!([1, 2, 3]));
                None
            }
            "binding" => {
                object.insert("binding".into(), "different".into());
                None
            }
            _ => unreachable!(),
        };
        fs::write(
            &journal,
            raw.unwrap_or_else(|| serde_json::to_vec(&value).unwrap()),
        )
        .unwrap();

        let before_count = store.revisions().unwrap().len();
        let result = restore_ide_revision(&store, &selected, "vscode", "op", b"outside\n");
        assert!(
            result.is_err() || matches!(result.unwrap(), DurableRestoreResult::Conflict),
            "case {case} did not fail closed"
        );
        assert_eq!(fs::read(&path).unwrap(), b"outside\n", "case {case}");
        assert_eq!(
            store.revisions().unwrap().len(),
            before_count,
            "case {case}"
        );
        assert_eq!(fs::read(&unrelated).unwrap(), b"sentinel\n", "case {case}");
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn malformed_and_inconsistent_restore_journals_fail_closed() {
        for case in [
            "truncated",
            "duplicate",
            "invalid-version",
            "illegal-state",
            "advanced-state",
            "rewound-state",
            "missing-target-revision",
            "wrong-file-path",
            "missing-drift",
            "wrong-drift",
            "missing-restore",
            "wrong-restore",
            "original-content",
            "target-content",
            "malformed-path",
            "oversized-path",
            "unknown-field",
            "removed-derived-field",
            "binding",
        ] {
            assert_corrupt_restore_fails_closed(case);
        }
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_privileged_mirror_remains_fail_closed() {
        let base = fs::canonicalize(std::env::temp_dir())
            .unwrap()
            .join(format!("bedit-macos-privileged-boundary-{}", nonce()));
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/file.txt");
        let canonical = Config::load(base.join("canonical"), &base.join("missing"), &base).unwrap();
        let mut mirror = Config::load(base.join("mirror"), &base.join("missing"), &base).unwrap();
        mirror.ownership = Some((unsafe { libc::getuid() }, unsafe { libc::getgid() }));
        let created = create_revision(
            &Store::with_mirror(canonical, mirror),
            &path,
            "vi",
            b"before\n",
            b"after\n",
        )
        .unwrap();
        assert!(created
            .mirror_warning
            .unwrap()
            .contains("supported only on Linux"));
        fs::remove_dir_all(base).unwrap();
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn macos_normal_restore_and_get_semantics() {
        let base = fs::canonicalize(std::env::temp_dir())
            .unwrap()
            .join(format!("bedit-macos-restore-{}", nonce()));
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/file.txt");
        fs::write(&path, b"after\n").unwrap();
        let config = Config::load(base.join("store"), &base.join("missing"), &base).unwrap();
        let store = Store::new(config);
        create_revision(&store, &path, "vi", b"before\n", b"after\n").unwrap();
        let revision = store.revisions().unwrap().pop().unwrap();
        assert_eq!(store.backup(&revision).unwrap(), b"before\n");
        assert_eq!(store.render(&revision).unwrap(), b"after\n");
        restore_revision(&store, &revision, false, "restore-backup").unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"before\n");
        assert_eq!(store.revisions().unwrap().len(), 2);
        fs::remove_dir_all(base).unwrap();
    }
}
