use std::collections::HashMap;
use std::env;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Config {
    pub root: PathBuf,
    pub access: PathBuf,
    pub backups: PathBuf,
    pub edits: PathBuf,
    pub dirs: PathBuf,
    pub tags: PathBuf,
    pub keep_backup_if_no_edit: bool,
    pub diff_tail_lines: usize,
    pub exclude: String,
}

impl Config {
    pub fn from_environment() -> io::Result<Self> {
        let home = env::var_os("HOME")
            .map(PathBuf::from)
            .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "HOME is not set"))?;
        let root = env::var_os("BEDIT_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join("bedit"));
        Self::load(root, &home.join(".bedit"), &home)
    }

    pub fn load(root: PathBuf, rc_path: &Path, home: &Path) -> io::Result<Self> {
        let mut values = HashMap::new();
        if rc_path.is_file() {
            for line in fs::read_to_string(rc_path)?.lines() {
                let line = line.trim().trim_end_matches('\r');
                if line.is_empty() || line.starts_with('#') {
                    continue;
                }
                let Some((key, value)) = line.split_once('=') else {
                    continue;
                };
                if key.chars().next().is_some_and(|c| c.is_ascii_alphabetic())
                    && key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
                {
                    values.insert(key.to_owned(), expand_home(value.trim(), home));
                }
            }
        }

        let location = |name: &str, default: &str| {
            values
                .get(name)
                .map(PathBuf::from)
                .unwrap_or_else(|| root.join(default))
        };

        let access = location("Access", "access");
        let backups = location("Backups", "backups");
        let edits = location("Edits", "edits");
        let dirs = location("Dirs", "dirs");
        let tags = location("Tags", "tags");

        Ok(Self {
            root,
            access,
            backups,
            edits,
            dirs,
            tags,
            keep_backup_if_no_edit: values.get("keepBackupIfNoEdit").map_or(true, |v| v != "0"),
            diff_tail_lines: values
                .get("DiffTailLines")
                .and_then(|v| v.parse().ok())
                .unwrap_or(20),
            exclude: values
                .get("exclude")
                .cloned()
                .unwrap_or_else(|| "*.log,*::_::a,*::_::b,*::_::d".to_owned()),
        })
    }
}

fn expand_home(value: &str, home: &Path) -> String {
    if value == "~" {
        return home.to_string_lossy().into_owned();
    }
    if let Some(rest) = value.strip_prefix("~/") {
        return home.join(rest).to_string_lossy().into_owned();
    }
    value.to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn loads_legacy_locations_and_values() {
        let base = std::env::temp_dir().join(format!("bedit-config-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(&base).unwrap();
        let rc = base.join(".bedit");
        fs::write(
            &rc,
            "Access=~/custom-access\nDiffTailLines=7\nkeepBackupIfNoEdit=0\n",
        )
        .unwrap();
        let config = Config::load(base.join("repo"), &rc, &base).unwrap();
        assert_eq!(config.access, base.join("custom-access"));
        assert_eq!(config.diff_tail_lines, 7);
        assert!(!config.keep_backup_if_no_edit);
        fs::remove_dir_all(base).unwrap();
    }
}
