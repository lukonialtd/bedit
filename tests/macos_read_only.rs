#![cfg(not(target_os = "linux"))]

use bedit::config::Config;
use bedit::paths::{directory_key, record_name};
use bedit::store::Store;
use std::fs;
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

#[test]
fn presents_preexisting_history_without_mutation() {
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let base = std::env::temp_dir().join(format!("bedit-macos-read-only-{nonce}"));
    let work = base.join("work");
    let root = base.join("store");
    for child in ["access", "backups", "edits", "dirs", "tags", "actors"] {
        fs::create_dir_all(root.join(child)).unwrap();
    }
    fs::create_dir_all(&work).unwrap();
    let path = work.join("read-only.txt");
    fs::write(&path, b"live state\n").unwrap();
    let key = directory_key(&work);
    let access = record_name(&key, "read-only.txt", 1, 'a');
    let backup = record_name(&key, "read-only.txt", 1, 'b');
    fs::write(
        root.join("access").join(access),
        format!("1\t1970-01-01 00:00:01 +0000\t{}\tvi\n", path.display()),
    )
    .unwrap();
    fs::write(root.join("backups").join(backup), b"preserved state\n").unwrap();

    let config = Config::load(root.clone(), &base.join("missing"), &base).unwrap();
    let store = Store::new(config);
    let revisions = store.revisions().unwrap();
    assert_eq!(revisions.len(), 1);
    assert_eq!(revisions[0].leaf, "read-only.txt");
    assert_eq!(store.render(&revisions[0]).unwrap(), b"preserved state\n");

    let output = Command::new(env!("CARGO_BIN_EXE_bedit-rust"))
        .arg("-h")
        .env("HOME", &base)
        .env("BEDIT_HOME", &root)
        .output()
        .unwrap();
    assert!(output.status.success());
    assert!(String::from_utf8_lossy(&output.stdout).contains("read-only.txt"));
    fs::remove_dir_all(base).unwrap();
}
