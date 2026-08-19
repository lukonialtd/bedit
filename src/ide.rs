use crate::mutation;
use crate::store::{Revision, Store};
use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, VecDeque};
use std::fs;
use std::io::{self, BufRead, Write};
use std::path::{Path, PathBuf};

const VERSION: u64 = 1;
const MAX_LINE_BYTES: usize = 1024 * 1024;
const MAX_IDEMPOTENCY_ENTRIES: usize = 4096;

#[derive(Debug, Deserialize, Serialize)]
struct Request {
    v: u64,
    id: String,
    method: String,
    #[serde(default)]
    params: Value,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Response {
    v: u64,
    id: String,
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    result: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<ProtocolError>,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
struct ProtocolError {
    code: String,
    message: String,
    retryable: bool,
}

#[derive(Clone)]
struct Track {
    path: PathBuf,
    baseline: Vec<u8>,
    prepared: Option<Vec<u8>>,
}

#[derive(Clone)]
struct Cached {
    fingerprint: String,
    response: Response,
}

pub struct Session {
    store: Store,
    negotiated: bool,
    client: Option<String>,
    tracks: BTreeMap<PathBuf, Track>,
    requests: BTreeMap<String, Cached>,
    request_order: VecDeque<String>,
    saves: BTreeMap<String, Cached>,
    save_order: VecDeque<String>,
}

impl Session {
    pub fn from_environment() -> io::Result<Self> {
        Ok(Self::new(Store::from_environment()?))
    }

    pub fn new(store: Store) -> Self {
        Self {
            store,
            negotiated: false,
            client: None,
            tracks: BTreeMap::new(),
            requests: BTreeMap::new(),
            request_order: VecDeque::new(),
            saves: BTreeMap::new(),
            save_order: VecDeque::new(),
        }
    }

    pub fn handle_line(&mut self, line: &str) -> Response {
        if line.len() > MAX_LINE_BYTES {
            return failure("", "request_too_large", "request exceeds 1 MiB", false);
        }
        let request: Request = match serde_json::from_str(line) {
            Ok(request) => request,
            Err(_) => return failure("", "invalid_json", "invalid JSON request", false),
        };
        if request.id.is_empty() {
            return failure("", "invalid_request", "request id must not be empty", false);
        }
        let fingerprint = match serde_json::to_string(&request) {
            Ok(value) => value,
            Err(_) => {
                return failure(
                    &request.id,
                    "invalid_request",
                    "cannot encode request",
                    false,
                )
            }
        };
        if let Some(cached) = self.requests.get(&request.id) {
            return if cached.fingerprint == fingerprint {
                cached.response.clone()
            } else {
                failure(
                    &request.id,
                    "id_conflict",
                    "request id was reused with different content",
                    false,
                )
            };
        }
        let response = self.dispatch(&request, &fingerprint);
        insert_bounded(
            &mut self.requests,
            &mut self.request_order,
            request.id.clone(),
            Cached {
                fingerprint,
                response: response.clone(),
            },
        );
        response
    }

    fn dispatch(&mut self, request: &Request, fingerprint: &str) -> Response {
        if request.v != VERSION {
            return failure(
                &request.id,
                "unsupported_version",
                "protocol version 1 is required",
                false,
            );
        }
        if request.method == "hello" {
            let versions = request.params.get("versions").and_then(Value::as_array);
            if !versions
                .is_some_and(|values| values.iter().any(|value| value.as_u64() == Some(VERSION)))
            {
                return failure(
                    &request.id,
                    "no_common_version",
                    "client must offer protocol version 1",
                    false,
                );
            }
            let client = match string_param(&request.params, "client") {
                Ok(client) if valid_client(client) => client,
                _ => {
                    return failure(
                        &request.id,
                        "invalid_client",
                        "client must match [a-z][a-z0-9-]{0,31}",
                        false,
                    )
                }
            };
            if self
                .client
                .as_deref()
                .is_some_and(|current| current != client)
            {
                return failure(
                    &request.id,
                    "client_conflict",
                    "client identity cannot change within a session",
                    false,
                );
            }
            self.client = Some(client.to_owned());
            self.negotiated = true;
            return success(
                &request.id,
                json!({
                    "version": VERSION,
                    "server": "bedit-ide",
                    "bedit_version": env!("CARGO_PKG_VERSION"),
                    "client": client
                }),
            );
        }
        if !self.negotiated {
            return failure(
                &request.id,
                "hello_required",
                "hello must complete before this method",
                false,
            );
        }
        match request.method.as_str() {
            "capabilities" => success(
                &request.id,
                json!({
                    "track_existing": true, "track_new": true, "prepare_save": true, "save": true,
                    "rename": true, "forget": true, "history": true,
                    "list_history": true, "revision_read": true, "durable_restore": true,
                    "save_as_overwrite": true, "remote_files": false,
                    "privileged": false
                }),
            ),
            "health" => success(
                &request.id,
                json!({"status": "ok", "tracked": self.tracks.len()}),
            ),
            "track_existing" => self.track_existing(request),
            "track_new" => self.track_new(request),
            "prepare_save" => self.prepare_save(request),
            "successful_save" => self.successful_save(request, fingerprint),
            "rename" => self.rename(request),
            "forget" => self.forget(request),
            "history" => self.history(request),
            "list_history" => self.list_history(request),
            "revision_read" => self.revision_read(request),
            "restore" => self.restore(request),
            _ => failure(
                &request.id,
                "unknown_method",
                "unknown protocol method",
                false,
            ),
        }
    }

    fn track_existing(&mut self, request: &Request) -> Response {
        let path = match existing_path(&request.params) {
            Ok(path) => path,
            Err(error) => return error.with_id(&request.id),
        };
        let baseline = match save_content(&request.params) {
            Ok(bytes) => bytes,
            Err(error) => return error.with_id(&request.id),
        };
        self.tracks.insert(
            path.clone(),
            Track {
                path: path.clone(),
                baseline,
                prepared: None,
            },
        );
        success(&request.id, json!({"path": path, "state": "protected"}))
    }

    fn track_new(&mut self, request: &Request) -> Response {
        let path = match new_path(&request.params) {
            Ok(path) => path,
            Err(error) => return error.with_id(&request.id),
        };
        if path.exists() {
            return failure(
                &request.id,
                "destination_exists",
                "new-file destination already exists",
                false,
            );
        }
        self.tracks.insert(
            path.clone(),
            Track {
                path: path.clone(),
                baseline: Vec::new(),
                prepared: None,
            },
        );
        success(&request.id, json!({"path": path, "state": "pending"}))
    }

    fn prepare_save(&mut self, request: &Request) -> Response {
        let path = match path_param(&request.params, "path", true) {
            Ok(path) => path,
            Err(error) => return error.with_id(&request.id),
        };
        let preimage = match save_content(&request.params) {
            Ok(bytes) => bytes,
            Err(error) => return error.with_id(&request.id),
        };
        let Some(track) = self.tracks.get_mut(&path) else {
            return failure(
                &request.id,
                "not_tracked",
                "file is not tracked in this session",
                false,
            );
        };
        track.prepared = Some(preimage);
        success(&request.id, json!({"path": path, "state": "prepared"}))
    }

    fn successful_save(&mut self, request: &Request, _fingerprint: &str) -> Response {
        let save_id = match string_param(&request.params, "save_id") {
            Ok(value) if !value.is_empty() && value.len() <= 128 => value,
            _ => {
                return failure(
                    &request.id,
                    "invalid_request",
                    "save_id must contain 1 to 128 UTF-8 bytes",
                    false,
                )
            }
        };
        let save_request_fingerprint = serde_json::to_string(&json!({
            "method": request.method,
            "params": request.params
        }))
        .unwrap_or_default();
        let path = match path_param(&request.params, "path", true) {
            Ok(path) => path,
            Err(error) => return error.with_id(&request.id),
        };
        let Some(track) = self.tracks.get_mut(&path) else {
            return failure(
                &request.id,
                "not_tracked",
                "file is not tracked in this session",
                false,
            );
        };
        let current = match save_content(&request.params) {
            Ok(bytes) => bytes,
            Err(error) => return error.with_id(&request.id),
        };
        let Some(prepared_baseline) = track.prepared.clone() else {
            return failure(
                &request.id,
                "save_not_prepared",
                "successful save has no proven immediate preimage",
                false,
            );
        };
        let save_fingerprint = serde_json::to_string(&json!({
            "save": save_request_fingerprint,
            "preimage": base64::engine::general_purpose::STANDARD.encode(&prepared_baseline)
        }))
        .unwrap_or_default();
        if let Some(cached) = self.saves.get(save_id) {
            let mut response = if cached.fingerprint == save_fingerprint {
                cached.response.clone()
            } else {
                failure(
                    &request.id,
                    "save_id_conflict",
                    "save id was reused with different content",
                    false,
                )
            };
            response.id.clone_from(&request.id);
            return response;
        }
        let client = self.client.as_deref().expect("negotiated client");
        let response = if current == prepared_baseline {
            let durable_identity = format!("{client}\0{save_id}");
            match mutation::record_ide_noop(
                &self.store,
                &path,
                client,
                &durable_identity,
                &save_fingerprint,
            ) {
                Ok(mutation::IdeNoopResult::Recorded | mutation::IdeNoopResult::Replayed) => {
                    track.baseline = current;
                    track.prepared = None;
                    success(&request.id, json!({"path": path, "created": false}))
                }
                Ok(mutation::IdeNoopResult::Conflict) => failure(
                    &request.id,
                    "save_id_conflict",
                    "save id was reused with different content",
                    false,
                ),
                Err(error) => io_failure(&request.id, "publication_failed", error),
            }
        } else {
            let durable_identity = format!("{client}\0{save_id}");
            match mutation::create_ide_revision(
                &self.store,
                &path,
                client,
                &durable_identity,
                &save_fingerprint,
                &prepared_baseline,
                &current,
            ) {
                Ok(
                    mutation::IdeRevisionResult::Created(created)
                    | mutation::IdeRevisionResult::Replayed(created),
                ) => {
                    track.baseline = current;
                    track.prepared = None;
                    success(
                        &request.id,
                        json!({
                            "path": path, "created": true, "revision": created.number,
                            "backup_only_fallback": created.backup_only_fallback,
                            "warning": created.mirror_warning
                        }),
                    )
                }
                Ok(mutation::IdeRevisionResult::Conflict) => failure(
                    &request.id,
                    "save_id_conflict",
                    "save id was reused with different content",
                    false,
                ),
                Err(error) => io_failure(&request.id, "publication_failed", error),
            }
        };
        insert_bounded(
            &mut self.saves,
            &mut self.save_order,
            save_id.to_owned(),
            Cached {
                fingerprint: save_fingerprint,
                response: response.clone(),
            },
        );
        response
    }

    fn rename(&mut self, request: &Request) -> Response {
        let old = match path_param(&request.params, "old_path", true) {
            Ok(path) => path,
            Err(error) => return error.with_id(&request.id),
        };
        let new = match path_param(&request.params, "new_path", true) {
            Ok(path) => path,
            Err(error) => return error.with_id(&request.id),
        };
        let Some(mut track) = self.tracks.remove(&old) else {
            return failure(
                &request.id,
                "not_tracked",
                "rename source is not tracked",
                false,
            );
        };
        match fs::read(&new) {
            Ok(current) if current == track.baseline => {
                track.path = new.clone();
                self.tracks.insert(new.clone(), track);
                success(&request.id, json!({"path": new, "created": false}))
            }
            Ok(_) => {
                self.tracks.insert(old, track);
                failure(
                    &request.id,
                    "rename_changed_content",
                    "rename destination content differs from baseline",
                    false,
                )
            }
            Err(error) => {
                self.tracks.insert(old, track);
                io_failure(&request.id, "read_failed", error)
            }
        }
    }

    fn forget(&mut self, request: &Request) -> Response {
        let path = match path_param(&request.params, "path", true) {
            Ok(path) => path,
            Err(error) => return error.with_id(&request.id),
        };
        let removed = self.tracks.remove(&path).is_some();
        success(&request.id, json!({"path": path, "forgotten": removed}))
    }

    fn history(&self, request: &Request) -> Response {
        let path = match path_param(&request.params, "path", true) {
            Ok(path) => path,
            Err(error) => return error.with_id(&request.id),
        };
        match revisions_for(&self.store, &path) {
            Ok(rows) => success(
                &request.id,
                Value::Array(rows.iter().map(revision_json).collect()),
            ),
            Err(error) => io_failure(&request.id, "history_failed", error),
        }
    }

    fn list_history(&self, request: &Request) -> Response {
        let path = match path_param(&request.params, "path", true) {
            Ok(path) => path,
            Err(error) => return error.with_id(&request.id),
        };
        let limit = request
            .params
            .get("limit")
            .and_then(Value::as_u64)
            .unwrap_or(50);
        if !(1..=100).contains(&limit) {
            return failure(
                &request.id,
                "invalid_request",
                "limit must be between 1 and 100",
                false,
            );
        }
        let offset = request
            .params
            .get("offset")
            .and_then(Value::as_u64)
            .unwrap_or(0);
        let offset = match usize::try_from(offset) {
            Ok(value) => value,
            Err(_) => return failure(&request.id, "invalid_request", "offset is too large", false),
        };
        match revisions_for(&self.store, &path) {
            Ok(mut rows) => {
                rows.reverse();
                let records: Vec<_> = rows
                    .iter()
                    .skip(offset)
                    .take(limit as usize)
                    .map(revision_json)
                    .collect();
                let next_offset =
                    (offset + records.len() < rows.len()).then_some(offset + records.len());
                success(
                    &request.id,
                    json!({"path": path, "records": records, "next_offset": next_offset}),
                )
            }
            Err(error) => io_failure(&request.id, "history_failed", error),
        }
    }

    fn revision_read(&self, request: &Request) -> Response {
        let revision = match self.select_revision(&request.params) {
            Ok(revision) => revision,
            Err(error) => return error.with_id(&request.id),
        };
        match self.store.render(&revision) {
            Ok(bytes) => success(
                &request.id,
                json!({
                    "revision": revision.number,
                    "encoding": "base64",
                    "content": base64::engine::general_purpose::STANDARD.encode(bytes)
                }),
            ),
            Err(error) => io_failure(&request.id, "revision_read_failed", error),
        }
    }

    fn restore(&mut self, request: &Request) -> Response {
        let revision = match self.select_revision(&request.params) {
            Ok(revision) => revision,
            Err(error) => return error.with_id(&request.id),
        };
        let restore_id = match string_param(&request.params, "restore_id") {
            Ok(value) if !value.is_empty() && value.len() <= 128 => value,
            _ => {
                return failure(
                    &request.id,
                    "invalid_request",
                    "restore_id must contain 1 to 128 UTF-8 bytes",
                    false,
                )
            }
        };
        let expected = match save_content(&request.params) {
            Ok(bytes) => bytes,
            Err(error) => return error.with_id(&request.id),
        };
        let client = self.client.as_deref().expect("negotiated client");
        match mutation::restore_ide_revision(&self.store, &revision, client, restore_id, &expected)
        {
            Ok(mutation::DurableRestoreResult::Completed {
                revision: created,
                recovered,
            }) => {
                if let Ok(bytes) = fs::read(&revision.access.path) {
                    self.tracks.insert(
                        revision.access.path.clone(),
                        Track {
                            path: revision.access.path.clone(),
                            baseline: bytes,
                            prepared: None,
                        },
                    );
                }
                success(
                    &request.id,
                    json!({"revision": created, "state": if recovered { "recovered" } else { "completed" }}),
                )
            }
            Ok(mutation::DurableRestoreResult::Conflict) => failure(
                &request.id,
                "restore_conflict",
                "restore operation conflicts with its recorded parameters or live state",
                false,
            ),
            Err(error) => io_failure(&request.id, "restore_failed", error),
        }
    }

    fn select_revision(&self, params: &Value) -> Result<Revision, ErrorTemplate> {
        let path = path_param(params, "path", true)?;
        let number = params
            .get("revision")
            .and_then(Value::as_u64)
            .ok_or_else(|| {
                ErrorTemplate::new("invalid_request", "revision must be an unsigned integer")
            })?;
        revisions_for(&self.store, &path)
            .map_err(|error| ErrorTemplate::new("history_failed", &error.to_string()))?
            .into_iter()
            .find(|revision| revision.number == number)
            .ok_or_else(|| {
                ErrorTemplate::new("revision_not_found", "revision was not found for path")
            })
    }
}

fn revision_json(revision: &Revision) -> Value {
    json!({"revision": revision.number, "epoch": revision.access.epoch,
        "editor": revision.access.editor, "actor": revision.actor,
        "tag": revision.tag, "kind": if revision.diff.is_none() { "access" } else { "edit" }})
}

fn revisions_for(store: &Store, path: &Path) -> io::Result<Vec<Revision>> {
    let mut rows: Vec<_> = store
        .revisions()?
        .into_iter()
        .filter(|revision| revision.access.path == path)
        .collect();
    rows.sort_by_key(|revision| revision.number);
    Ok(rows)
}

fn existing_path(params: &Value) -> Result<PathBuf, ErrorTemplate> {
    path_param(params, "path", false)
}

fn new_path(params: &Value) -> Result<PathBuf, ErrorTemplate> {
    path_param(params, "path", true)
}

fn path_param(params: &Value, name: &str, allow_missing: bool) -> Result<PathBuf, ErrorTemplate> {
    let raw = string_param(params, name)?;
    let path = Path::new(raw);
    if !path.is_absolute() {
        return Err(ErrorTemplate::new("invalid_path", "path must be absolute"));
    }
    if allow_missing {
        let parent = path
            .parent()
            .ok_or_else(|| ErrorTemplate::new("invalid_path", "path has no parent"))?;
        let parent = fs::canonicalize(parent)
            .map_err(|_| ErrorTemplate::new("invalid_path", "path parent is unavailable"))?;
        let leaf = path
            .file_name()
            .ok_or_else(|| ErrorTemplate::new("invalid_path", "path has no file name"))?;
        Ok(parent.join(leaf))
    } else {
        let canonical = fs::canonicalize(path)
            .map_err(|_| ErrorTemplate::new("file_unavailable", "file is unavailable"))?;
        if !canonical.is_file() {
            return Err(ErrorTemplate::new(
                "unsupported_file_type",
                "path is not a regular file",
            ));
        }
        Ok(canonical)
    }
}

fn string_param<'a>(params: &'a Value, name: &str) -> Result<&'a str, ErrorTemplate> {
    params
        .get(name)
        .and_then(Value::as_str)
        .ok_or_else(|| ErrorTemplate::new("invalid_request", &format!("{name} must be a string")))
}

fn valid_client(client: &str) -> bool {
    let mut chars = client.chars();
    matches!(chars.next(), Some(first) if first.is_ascii_lowercase())
        && client.len() <= 32
        && chars.all(|character| {
            character.is_ascii_lowercase() || character.is_ascii_digit() || character == '-'
        })
}

fn save_content(params: &Value) -> Result<Vec<u8>, ErrorTemplate> {
    let content = params
        .get("content")
        .and_then(Value::as_object)
        .ok_or_else(|| ErrorTemplate::new("invalid_content", "content must be an object"))?;
    if content.get("encoding").and_then(Value::as_str) != Some("base64") {
        return Err(ErrorTemplate::new(
            "unsupported_encoding",
            "content encoding must be base64",
        ));
    }
    let data = content
        .get("data")
        .and_then(Value::as_str)
        .ok_or_else(|| ErrorTemplate::new("invalid_content", "content data must be a string"))?;
    base64::engine::general_purpose::STANDARD
        .decode(data)
        .map_err(|_| ErrorTemplate::new("invalid_content", "content data is not valid base64"))
}

#[derive(Debug)]
struct ErrorTemplate {
    code: String,
    message: String,
}
impl ErrorTemplate {
    fn new(code: &str, message: &str) -> Self {
        Self {
            code: code.to_owned(),
            message: message.to_owned(),
        }
    }
    fn with_id(self, id: &str) -> Response {
        failure(id, &self.code, &self.message, false)
    }
}

fn success(id: &str, result: Value) -> Response {
    Response {
        v: VERSION,
        id: id.to_owned(),
        ok: true,
        result: Some(result),
        error: None,
    }
}
fn failure(id: &str, code: &str, message: &str, retryable: bool) -> Response {
    Response {
        v: VERSION,
        id: id.to_owned(),
        ok: false,
        result: None,
        error: Some(ProtocolError {
            code: code.to_owned(),
            message: message.to_owned(),
            retryable,
        }),
    }
}
fn io_failure(id: &str, code: &str, error: io::Error) -> Response {
    failure(
        id,
        code,
        &error.to_string(),
        matches!(
            error.kind(),
            io::ErrorKind::Interrupted | io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
        ),
    )
}

fn insert_bounded(
    map: &mut BTreeMap<String, Cached>,
    order: &mut VecDeque<String>,
    key: String,
    value: Cached,
) {
    if map.len() == MAX_IDEMPOTENCY_ENTRIES {
        if let Some(oldest) = order.pop_front() {
            map.remove(&oldest);
        }
    }
    order.push_back(key.clone());
    map.insert(key, value);
}

pub fn run_stdio<R: BufRead, W: Write>(
    reader: R,
    mut writer: W,
    session: &mut Session,
) -> io::Result<()> {
    for line in reader.lines() {
        let line = line?;
        let durable_mutation = serde_json::from_str::<Request>(&line).is_ok_and(|request| {
            request.method == "successful_save" || request.method == "restore"
        });
        let response = session.handle_line(&line);
        if durable_mutation && response.ok {
            after_publication_before_ack_checkpoint()?;
        }
        serde_json::to_writer(&mut writer, &response)?;
        writer.write_all(b"\n")?;
        writer.flush()?;
    }
    Ok(())
}

fn after_publication_before_ack_checkpoint() -> io::Result<()> {
    #[cfg(debug_assertions)]
    if std::env::var_os("BEDIT_TESTING").as_deref() == Some(std::ffi::OsStr::new("1")) {
        if let (Some(marker), Some(release)) = (
            std::env::var_os("BEDIT_TEST_IDE_AFTER_PUBLICATION_MARKER"),
            std::env::var_os("BEDIT_TEST_IDE_AFTER_PUBLICATION_CONTINUE"),
        ) {
            fs::write(&marker, b"published\n")?;
            while !Path::new(&release).exists() {
                std::thread::yield_now();
            }
        }
    }
    Ok(())
}

pub fn stdio_main() -> i32 {
    let mut session = match Session::from_environment() {
        Ok(session) => session,
        Err(error) => {
            eprintln!("bedit-ide: {error}");
            return 1;
        }
    };
    match run_stdio(io::stdin().lock(), io::stdout().lock(), &mut session) {
        Ok(()) => 0,
        Err(error) => {
            eprintln!("bedit-ide: {error}");
            1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn fixture() -> (PathBuf, Session) {
        let root = std::env::temp_dir().join(format!(
            "bedit-ide-test-{}-{}",
            std::process::id(),
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&root).unwrap();
        let repo = root.join("repo");
        let config = Config::load(repo, &root.join("missing.rc"), &root).unwrap();
        (root, Session::new(Store::new(config)))
    }
    fn call(session: &mut Session, id: &str, method: &str, params: Value) -> Response {
        if method == "successful_save" {
            let path = path_param(&params, "path", true).unwrap();
            let baseline = session.tracks.get(&path).unwrap().baseline.clone();
            return call_save_with_preimage(session, id, params, &baseline);
        }
        session.handle_line(&json!({"v":1,"id":id,"method":method,"params":params}).to_string())
    }
    fn call_save_with_preimage(
        session: &mut Session,
        id: &str,
        params: Value,
        preimage: &[u8],
    ) -> Response {
        let path = path_param(&params, "path", true).unwrap();
        let preparation = json!({
            "v":1,
            "id":format!("prepare-{id}-{}", session.requests.len()),
            "method":"prepare_save",
            "params":{"path":path,"content":{
                "encoding":"base64",
                "data":base64::engine::general_purpose::STANDARD.encode(preimage)
            }}
        });
        assert!(session.handle_line(&preparation.to_string()).ok);
        session.handle_line(
            &json!({"v":1,"id":id,"method":"successful_save","params":params}).to_string(),
        )
    }
    fn hello(session: &mut Session) {
        assert!(
            call(
                session,
                "hello",
                "hello",
                json!({"versions":[1],"client":"vscode"})
            )
            .ok
        );
    }
    fn saved(path: &Path, save_id: &str, bytes: &[u8]) -> Value {
        json!({
            "path": path,
            "save_id": save_id,
            "content": {
                "encoding": "base64",
                "data": base64::engine::general_purpose::STANDARD.encode(bytes)
            }
        })
    }
    fn tracked(path: &Path, bytes: &[u8]) -> Value {
        json!({
            "path": path,
            "content": {
                "encoding": "base64",
                "data": base64::engine::general_purpose::STANDARD.encode(bytes)
            }
        })
    }

    #[test]
    fn save_contract_and_request_idempotency() {
        let (root, mut session) = fixture();
        let path = root.join("file.txt");
        fs::write(&path, b"one\n").unwrap();
        hello(&mut session);
        assert!(
            call(
                &mut session,
                "open",
                "track_existing",
                tracked(&path, b"one\n")
            )
            .ok
        );
        assert_eq!(session.store.revisions().unwrap().len(), 0);
        fs::write(&path, b"two\n").unwrap();
        let first = call(
            &mut session,
            "save-req",
            "successful_save",
            saved(&path, "save-1", b"two\n"),
        );
        assert_eq!(first.result.as_ref().unwrap()["created"], true);
        assert_eq!(session.store.revisions().unwrap().len(), 1);
        assert_eq!(
            call(
                &mut session,
                "save-req",
                "successful_save",
                saved(&path, "save-1", b"two\n")
            ),
            first
        );
        assert_eq!(
            call_save_with_preimage(
                &mut session,
                "save-retry-new-request",
                saved(&path, "save-1", b"two\n"),
                b"one\n",
            )
            .result,
            first.result
        );
        assert_eq!(session.store.revisions().unwrap().len(), 1);
        assert_eq!(
            call(
                &mut session,
                "noop",
                "successful_save",
                saved(&path, "save-2", b"two\n")
            )
            .result
            .unwrap()["created"],
            false
        );
        fs::write(&path, b"three\n").unwrap();
        assert!(
            call(
                &mut session,
                "again",
                "successful_save",
                saved(&path, "save-3", b"three\n")
            )
            .ok
        );
        assert_eq!(session.store.revisions().unwrap().len(), 2);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn new_rename_forget_history_read_and_restore() {
        let (root, mut session) = fixture();
        hello(&mut session);
        let path = root.join("new.txt");
        assert!(call(&mut session, "new", "track_new", json!({"path":path})).ok);
        fs::write(&path, b"created\n").unwrap();
        assert!(
            call(
                &mut session,
                "first",
                "successful_save",
                saved(&path, "first", b"created\n")
            )
            .ok
        );
        let renamed = root.join("renamed.txt");
        fs::rename(&path, &renamed).unwrap();
        assert!(
            call(
                &mut session,
                "rename",
                "rename",
                json!({"old_path":path,"new_path":renamed})
            )
            .ok
        );
        assert_eq!(session.store.revisions().unwrap().len(), 1);
        fs::write(&renamed, b"changed\n").unwrap();
        assert!(
            call(
                &mut session,
                "save",
                "successful_save",
                saved(&renamed, "second", b"changed\n")
            )
            .ok
        );
        let history = call(&mut session, "history", "history", json!({"path":renamed}));
        assert_eq!(history.result.unwrap().as_array().unwrap().len(), 1);
        let read = call(
            &mut session,
            "read",
            "revision_read",
            json!({"path":renamed,"revision":1}),
        );
        assert_eq!(
            base64::engine::general_purpose::STANDARD
                .decode(read.result.unwrap()["content"].as_str().unwrap())
                .unwrap(),
            b"changed\n"
        );
        fs::write(&renamed, b"outside\n").unwrap();
        assert!(
            call(
                &mut session,
                "restore",
                "restore",
                json!({"path":renamed,"revision":1,"restore_id":"restore-one","content":{
                    "encoding":"base64","data":base64::engine::general_purpose::STANDARD.encode(b"outside\n")
                }})
            )
            .ok
        );
        assert_eq!(fs::read(&renamed).unwrap(), b"changed\n");
        assert!(call(&mut session, "forget", "forget", json!({"path":renamed})).ok);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn durable_restore_recovers_every_journal_boundary_once() {
        let stages = [
            "before-restore-reservation",
            "after-restore-reservation",
            "before-live-drift-publication",
            "after-live-drift-publication",
            "before-live-file-replacement",
            "after-live-file-replacement",
            "before-restore-revision-publication",
            "after-restore-revision-publication",
            "after-restore-committed",
        ];
        for stage in stages {
            let (root, mut session) = fixture();
            let path = root.join("restore.txt");
            fs::write(&path, b"one\n").unwrap();
            hello(&mut session);
            call(
                &mut session,
                "open",
                "track_existing",
                tracked(&path, b"one\n"),
            );
            fs::write(&path, b"two\n").unwrap();
            assert!(
                call(
                    &mut session,
                    "save",
                    "successful_save",
                    saved(&path, "save", b"two\n")
                )
                .ok
            );
            fs::write(&path, b"outside\n").unwrap();
            let params = json!({"path":path,"revision":1,"restore_id":format!("restore-{stage}"),"content":{
                "encoding":"base64","data":base64::engine::general_purpose::STANDARD.encode(b"outside\n")
            }});
            std::env::set_var("BEDIT_TESTING", "1");
            std::env::set_var("BEDIT_TEST_RESTORE_FAIL_STAGE", stage);
            assert!(
                !call(
                    &mut session,
                    &format!("first-{stage}"),
                    "restore",
                    params.clone()
                )
                .ok
            );
            std::env::remove_var("BEDIT_TEST_RESTORE_FAIL_STAGE");
            let result = call(
                &mut session,
                &format!("retry-{stage}"),
                "restore",
                params.clone(),
            );
            assert!(result.ok, "stage {stage}: {result:?}");
            let again = call(&mut session, &format!("again-{stage}"), "restore", params);
            assert!(again.ok);
            assert_eq!(fs::read(&path).unwrap(), b"two\n", "stage {stage}");
            let rows = session.store.revisions().unwrap();
            assert_eq!(rows.len(), 3, "stage {stage}");
            assert_eq!(
                rows.iter()
                    .filter(|row| row.access.editor == "sync")
                    .count(),
                1
            );
            assert_eq!(
                rows.iter()
                    .filter(|row| row.access.editor == "vscode-restore")
                    .count(),
                1
            );
            std::env::remove_var("BEDIT_TESTING");
            fs::remove_dir_all(root).unwrap();
        }
    }

    #[test]
    fn bounded_history_and_restore_identity_conflicts_fail_closed() {
        let (root, mut session) = fixture();
        let path = root.join("bounded.txt");
        fs::write(&path, b"zero\n").unwrap();
        hello(&mut session);
        assert!(
            call(
                &mut session,
                "open",
                "track_existing",
                tracked(&path, b"zero\n")
            )
            .ok
        );
        for number in 1..=105 {
            let bytes = format!("value-{number}\n");
            fs::write(&path, &bytes).unwrap();
            assert!(
                call(
                    &mut session,
                    &format!("save-{number}"),
                    "successful_save",
                    saved(&path, &format!("save-{number}"), bytes.as_bytes())
                )
                .ok
            );
        }
        let first = call(
            &mut session,
            "page-one",
            "list_history",
            json!({"path":path,"limit":100,"offset":0}),
        )
        .result
        .unwrap();
        assert_eq!(first["records"].as_array().unwrap().len(), 100);
        assert_eq!(first["records"][0]["revision"], 105);
        assert_eq!(first["next_offset"], 100);
        let second = call(
            &mut session,
            "page-two",
            "list_history",
            json!({"path":path,"limit":100,"offset":100}),
        )
        .result
        .unwrap();
        assert_eq!(second["records"].as_array().unwrap().len(), 5);
        assert!(second["next_offset"].is_null());
        assert_eq!(
            call(
                &mut session,
                "too-many",
                "list_history",
                json!({"path":path,"limit":101})
            )
            .error
            .unwrap()
            .code,
            "invalid_request"
        );

        let expected = fs::read(&path).unwrap();
        let restore = json!({"path":path,"revision":1,"restore_id":"immutable","content":{
            "encoding":"base64","data":base64::engine::general_purpose::STANDARD.encode(&expected)}});
        assert!(call(&mut session, "restore", "restore", restore).ok);
        let conflict = json!({"path":path,"revision":2,"restore_id":"immutable","content":{
            "encoding":"base64","data":base64::engine::general_purpose::STANDARD.encode(&expected)}});
        assert_eq!(
            call(&mut session, "conflict", "restore", conflict)
                .error
                .unwrap()
                .code,
            "restore_conflict"
        );
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn negotiation_conflicts_and_new_overwrite_fail_closed() {
        let (root, mut session) = fixture();
        assert_eq!(
            call(&mut session, "early", "health", json!({}))
                .error
                .unwrap()
                .code,
            "hello_required"
        );
        hello(&mut session);
        let path = root.join("exists");
        fs::write(&path, b"data").unwrap();
        assert_eq!(
            call(&mut session, "new", "track_new", json!({"path":path}))
                .error
                .unwrap()
                .code,
            "destination_exists"
        );
        assert_eq!(
            call(&mut session, "hello", "health", json!({}))
                .error
                .unwrap()
                .code,
            "id_conflict"
        );
        let mut invalid = Session::new(Store::new(session.store.config().clone()));
        assert_eq!(
            call(
                &mut invalid,
                "bad-client",
                "hello",
                json!({"versions":[1],"client":"VS Code/../../actor"})
            )
            .error
            .unwrap()
            .code,
            "invalid_client"
        );
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn restart_rebaselines_and_concurrent_engine_writer_keeps_unique_revisions() {
        let (root, mut session) = fixture();
        let path = root.join("shared.txt");
        fs::write(&path, b"one\n").unwrap();
        hello(&mut session);
        assert!(
            call(
                &mut session,
                "open",
                "track_existing",
                tracked(&path, b"one\n")
            )
            .ok
        );

        let config = session.store.config().clone();
        let thread_path = path.clone();
        let barrier = std::sync::Arc::new(std::sync::Barrier::new(2));
        let writer_barrier = barrier.clone();
        let writer = std::thread::spawn(move || {
            writer_barrier.wait();
            mutation::create_revision(&Store::new(config), &thread_path, "cli", b"one\n", b"cli\n")
                .unwrap()
                .number
        });
        fs::write(&path, b"ide\n").unwrap();
        barrier.wait();
        let ide = call(
            &mut session,
            "save",
            "successful_save",
            saved(&path, "concurrent", b"ide\n"),
        );
        let cli_number = writer.join().unwrap();
        let ide_number = ide.result.unwrap()["revision"].as_u64().unwrap();
        assert_ne!(cli_number, ide_number);
        assert_eq!(session.store.revisions().unwrap().len(), 2);

        let mut restarted = Session::new(Store::new(session.store.config().clone()));
        hello(&mut restarted);
        assert!(
            call(
                &mut restarted,
                "reopen",
                "track_existing",
                tracked(&path, b"ide\n")
            )
            .ok
        );
        assert_eq!(restarted.store.revisions().unwrap().len(), 2);
        fs::write(&path, b"after restart\n").unwrap();
        assert!(
            call(
                &mut restarted,
                "after",
                "successful_save",
                saved(&path, "after-restart", b"after restart\n")
            )
            .ok
        );
        assert_eq!(restarted.store.revisions().unwrap().len(), 3);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn supplied_save_bytes_preserve_every_intermediate_state_and_client_metadata() {
        let (root, mut session) = fixture();
        let path = root.join("rapid.txt");
        fs::write(&path, b"three\n").unwrap();
        hello(&mut session);
        assert!(
            call(
                &mut session,
                "open",
                "track_existing",
                tracked(&path, b"zero\n")
            )
            .ok
        );

        // Both the open baseline and each queued save are supplied immutable
        // bytes; the live pathname is already at the final state throughout.
        for (id, bytes) in [
            ("rapid-1", b"one\n".as_slice()),
            ("rapid-2", b"two\n".as_slice()),
            ("rapid-3", b"three\n".as_slice()),
        ] {
            assert!(call(&mut session, id, "successful_save", saved(&path, id, bytes)).ok);
        }
        let revisions = session.store.revisions().unwrap();
        assert_eq!(revisions.len(), 3);
        assert_eq!(session.store.render(&revisions[0]).unwrap(), b"one\n");
        assert_eq!(session.store.render(&revisions[1]).unwrap(), b"two\n");
        assert_eq!(session.store.render(&revisions[2]).unwrap(), b"three\n");
        assert!(revisions
            .iter()
            .all(|revision| revision.access.editor == "vscode"));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn durable_save_identity_survives_restart_eviction_and_cross_session_replay() {
        let (root, mut first) = fixture();
        let path = root.join("durable.txt");
        fs::write(&path, b"one\n").unwrap();
        hello(&mut first);
        assert!(
            call(
                &mut first,
                "open",
                "track_existing",
                tracked(&path, b"zero\n")
            )
            .ok
        );
        let published = call(
            &mut first,
            "publish",
            "successful_save",
            saved(&path, "durable-save", b"one\n"),
        );
        assert_eq!(published.result.as_ref().unwrap()["revision"], 1);

        for index in 0..(MAX_IDEMPOTENCY_ENTRIES + 1) {
            assert!(call(&mut first, &format!("health-{index}"), "health", json!({})).ok);
        }

        let mut restarted = Session::new(Store::new(first.store.config().clone()));
        hello(&mut restarted);
        assert!(
            call(
                &mut restarted,
                "reopen",
                "track_existing",
                tracked(&path, b"zero\n")
            )
            .ok
        );
        let replay = call(
            &mut restarted,
            "retry",
            "successful_save",
            saved(&path, "durable-save", b"one\n"),
        );
        assert_eq!(replay.result.as_ref().unwrap()["revision"], 1);
        assert_eq!(restarted.store.revisions().unwrap().len(), 1);

        let mut concurrent = Session::new(Store::new(first.store.config().clone()));
        hello(&mut concurrent);
        assert!(
            call(
                &mut concurrent,
                "open-2",
                "track_existing",
                tracked(&path, b"zero\n")
            )
            .ok
        );
        assert!(
            call(
                &mut concurrent,
                "retry-2",
                "successful_save",
                saved(&path, "durable-save", b"one\n"),
            )
            .ok
        );
        assert_eq!(concurrent.store.revisions().unwrap().len(), 1);

        let conflict = call(
            &mut concurrent,
            "conflict",
            "successful_save",
            saved(&path, "durable-save", b"different\n"),
        );
        assert_eq!(conflict.error.unwrap().code, "save_id_conflict");
        assert_eq!(concurrent.store.revisions().unwrap().len(), 1);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn separate_save_id_is_not_conflated_by_identical_payload_bytes() {
        let (root, mut session) = fixture();
        let path = root.join("identical.txt");
        fs::write(&path, b"same\n").unwrap();
        hello(&mut session);
        assert!(
            call(
                &mut session,
                "open",
                "track_existing",
                tracked(&path, b"before\n")
            )
            .ok
        );
        assert_eq!(
            call(
                &mut session,
                "first",
                "successful_save",
                saved(&path, "identity-one", b"same\n"),
            )
            .result
            .unwrap()["created"],
            true
        );
        assert_eq!(
            call(
                &mut session,
                "second",
                "successful_save",
                saved(&path, "identity-two", b"same\n"),
            )
            .result
            .unwrap()["created"],
            false
        );
        assert_eq!(session.store.revisions().unwrap().len(), 1);
        let mut restarted = Session::new(Store::new(session.store.config().clone()));
        hello(&mut restarted);
        assert!(
            call(
                &mut restarted,
                "reopen",
                "track_existing",
                tracked(&path, b"same\n")
            )
            .ok
        );
        let conflict = call(
            &mut restarted,
            "reuse-noop",
            "successful_save",
            saved(&path, "identity-two", b"different\n"),
        );
        assert_eq!(conflict.error.unwrap().code, "save_id_conflict");
        assert_eq!(restarted.store.revisions().unwrap().len(), 1);
        fs::remove_dir_all(root).unwrap();
    }
}
