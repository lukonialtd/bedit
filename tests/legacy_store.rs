use bedit::config::Config;
use bedit::paths::{directory_key, record_name};
use bedit::store::Store;
use std::fs;
use std::path::PathBuf;
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

fn fixture() -> (PathBuf, PathBuf) {
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let root =
        std::env::temp_dir().join(format!("bedit-rust-fixture-{}-{nonce}", std::process::id()));
    let work = root.join("work");
    let store = root.join("store");
    fs::create_dir_all(&work).unwrap();
    fs::create_dir_all(&store).unwrap();
    let file = work.join("a.txt");
    fs::write(&file, "before\n").unwrap();
    let script = b"1c\nafter\n.\nw\nq\n";
    let mut child = Command::new(format!(
        "{}/target/debug/bed-rust",
        env!("CARGO_MANIFEST_DIR")
    ))
    .arg(&file)
    .env("BEDIT_HOME", &store)
    .env("HOME", &root)
    .stdin(std::process::Stdio::piped())
    .stdout(std::process::Stdio::null())
    .spawn()
    .unwrap();
    use std::io::Write;
    child.stdin.take().unwrap().write_all(script).unwrap();
    assert!(child.wait().unwrap().success());
    (root, file)
}

#[test]
fn reads_and_renders_a_legacy_format_store() {
    let (root, file) = fixture();
    let home = root.clone();
    let config = Config::load(root.join("store"), &root.join("missing-rc"), &home).unwrap();
    let store = Store::new(config);
    let revisions = store.revisions().unwrap();
    assert_eq!(revisions.len(), 1);
    let canonical_file = fs::canonicalize(&file).unwrap();
    assert_eq!(revisions[0].access.path, canonical_file);
    assert_eq!(fs::read(&revisions[0].backup).unwrap(), b"before\n");
    assert_eq!(store.render(&revisions[0]).unwrap(), b"after\n");
    let index = store.index_entries().unwrap();
    assert_eq!(index.len(), 3);
    assert_eq!(index[0].branch, canonical_file.parent().unwrap());
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn reads_backup_only_revision_as_complete_state() {
    let (root, file) = fixture();
    let key = directory_key(file.parent().unwrap());
    let store_root = root.join("store");
    let access_name = record_name(&key, "only.txt", 1, 'a');
    let backup_name = record_name(&key, "only.txt", 1, 'b');
    fs::write(
        store_root.join("access").join(access_name),
        format!("1\t1970-01-01 00:00:01 +0000\t{}\ted\n", file.display()),
    )
    .unwrap();
    fs::write(store_root.join("backups").join(backup_name), "preserved\n").unwrap();
    let config = Config::load(store_root, &root.join("missing-rc"), &root).unwrap();
    let store = Store::new(config);
    let revision = store
        .revisions()
        .unwrap()
        .into_iter()
        .find(|revision| revision.leaf == "only.txt")
        .unwrap();
    assert!(revision.diff.is_none());
    assert_eq!(store.render(&revision).unwrap(), b"preserved\n");
    fs::remove_dir_all(root).unwrap();
}
