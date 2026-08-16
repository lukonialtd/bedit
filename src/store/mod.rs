use crate::config::Config;
use crate::paths::{parse_record_name, record_path};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AccessRecord {
    pub epoch: u64,
    pub stamp: String,
    pub path: PathBuf,
    pub editor: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Revision {
    pub key: String,
    pub leaf: String,
    pub number: u64,
    pub access: AccessRecord,
    pub backup: PathBuf,
    pub diff: Option<PathBuf>,
    pub tag: Option<String>,
    pub actor: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IndexEntry {
    pub branch: PathBuf,
    pub leaf: String,
    pub revision: u64,
    pub kind: char,
    pub target: PathBuf,
}

pub struct Store {
    config: Config,
    mirror: Option<Config>,
}

impl Store {
    pub fn new(config: Config) -> Self {
        Self {
            config,
            mirror: None,
        }
    }

    pub fn with_mirror(config: Config, mirror: Config) -> Self {
        Self {
            config,
            mirror: Some(mirror),
        }
    }

    pub fn from_environment() -> io::Result<Self> {
        let (config, mirror) = Config::targets_from_environment()?;
        Ok(Self { config, mirror })
    }

    pub fn config(&self) -> &Config {
        &self.config
    }

    pub fn mirror_config(&self) -> Option<&Config> {
        self.mirror.as_ref()
    }

    pub fn revisions(&self) -> io::Result<Vec<Revision>> {
        let mut revisions = Vec::new();
        if !self.config.access.is_dir() {
            return Ok(revisions);
        }
        for entry in fs::read_dir(&self.config.access)? {
            let entry = entry?;
            let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                continue;
            };
            let Some((key, leaf, number)) = parse_record_name(&name, 'a') else {
                continue;
            };
            let access = parse_access_record(&entry.path())?;
            let backup = record_path(&self.config.backups, &key, &leaf, number, 'b');
            if !backup.is_file() {
                continue;
            }
            let diff_path = record_path(&self.config.edits, &key, &leaf, number, 'd');
            let tag_path = record_path(&self.config.tags, &key, &leaf, number, 't');
            let tag = if tag_path.is_file() {
                Some(
                    fs::read_to_string(tag_path)?
                        .trim_end_matches(['\r', '\n'])
                        .to_owned(),
                )
            } else {
                None
            };
            let actor_path = record_path(&self.config.actors, &key, &leaf, number, 'u');
            let actor = if actor_path.is_file() {
                fs::read_to_string(actor_path)?
                    .trim_end_matches(['\r', '\n'])
                    .to_owned()
            } else {
                self.config.history_owner.clone()
            };
            revisions.push(Revision {
                key,
                leaf,
                number,
                access,
                backup,
                diff: diff_path.is_file().then_some(diff_path),
                tag,
                actor,
            });
        }
        revisions.sort_by(|a, b| {
            a.access
                .path
                .cmp(&b.access.path)
                .then(a.number.cmp(&b.number))
        });
        Ok(revisions)
    }

    pub fn index_entries(&self) -> io::Result<Vec<IndexEntry>> {
        let mut result = Vec::new();
        if !self.config.dirs.is_dir() {
            return Ok(result);
        }
        for directory in fs::read_dir(&self.config.dirs)? {
            let directory = directory?;
            if !directory.file_type()?.is_dir() {
                continue;
            }
            let branch =
                PathBuf::from(fs::read_to_string(directory.path().join(".branch"))?.trim());
            for entry in fs::read_dir(directory.path())? {
                let entry = entry?;
                let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                    continue;
                };
                if name == ".branch" {
                    continue;
                }
                for kind in ['a', 'b', 'd'] {
                    let synthetic = format!("index::_::{name}");
                    if let Some((_, leaf, revision)) = parse_record_name(&synthetic, kind) {
                        result.push(IndexEntry {
                            branch: branch.clone(),
                            leaf,
                            revision,
                            kind,
                            target: fs::read_link(entry.path())?,
                        });
                        break;
                    }
                }
            }
        }
        result.sort_by(|a, b| {
            a.branch
                .cmp(&b.branch)
                .then(a.leaf.cmp(&b.leaf))
                .then(a.revision.cmp(&b.revision))
                .then(a.kind.cmp(&b.kind))
        });
        Ok(result)
    }

    pub fn render(&self, revision: &Revision) -> io::Result<Vec<u8>> {
        let Some(diff) = &revision.diff else {
            return fs::read(&revision.backup);
        };
        render_with_patch(&self.config.root, &revision.backup, diff)
    }
}

pub fn parse_access_record(path: &Path) -> io::Result<AccessRecord> {
    let content = fs::read(path)?;
    let line = content.split(|b| *b == b'\n').next().unwrap_or(&[]);
    let normalized: Vec<u8> = line
        .iter()
        .map(|byte| if *byte == 0 { b'\t' } else { *byte })
        .collect();
    let text = String::from_utf8(normalized)
        .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
    let mut fields = text.splitn(4, '\t');
    let epoch = fields
        .next()
        .and_then(|value| value.parse().ok())
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "invalid access epoch"))?;
    let stamp = fields
        .next()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "missing access stamp"))?;
    let file = fields
        .next()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "missing access path"))?;
    let editor = fields
        .next()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "missing access editor"))?;
    Ok(AccessRecord {
        epoch,
        stamp: stamp.to_owned(),
        path: PathBuf::from(file),
        editor: editor.to_owned(),
    })
}

fn render_with_patch(root: &Path, backup: &Path, diff: &Path) -> io::Result<Vec<u8>> {
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let temporary = root.join(format!(".rust-render-{}-{nonce}", std::process::id()));
    fs::create_dir_all(&temporary)?;
    let output = temporary.join("out");
    let status = Command::new("patch")
        .args(["-s", "-N", "-o"])
        .arg(&output)
        .arg(backup)
        .arg(diff)
        .status();
    let rendered = match status {
        Ok(status) if status.success() => fs::read(&output),
        Ok(status) => Err(io::Error::other(format!("patch exited with {status}"))),
        Err(error) => Err(error),
    };
    let _ = fs::remove_dir_all(&temporary);
    rendered
}
