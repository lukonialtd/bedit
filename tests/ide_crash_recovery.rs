use base64::Engine;
use serde_json::{json, Value};
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

struct Agent {
    child: Child,
    input: ChildStdin,
    output: BufReader<ChildStdout>,
}

impl Agent {
    fn start(root: &Path, hooks: &[(&str, &Path)]) -> Self {
        let mut command = Command::new(env!("CARGO_BIN_EXE_bedit-ide"));
        command
            .env("HOME", root.join("home"))
            .env("BEDIT_HOME", root.join("repo"))
            .env("BEDIT_TESTING", "1")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit());
        for (name, value) in hooks {
            command.env(name, value);
        }
        let mut child = command.spawn().unwrap();
        let input = child.stdin.take().unwrap();
        let output = BufReader::new(child.stdout.take().unwrap());
        Self {
            child,
            input,
            output,
        }
    }

    fn send(&mut self, id: &str, method: &str, params: Value) {
        writeln!(
            self.input,
            "{}",
            json!({"v":1,"id":id,"method":method,"params":params})
        )
        .unwrap();
        self.input.flush().unwrap();
    }

    fn response(&mut self) -> Value {
        let mut line = String::new();
        self.output.read_line(&mut line).unwrap();
        serde_json::from_str(&line).unwrap()
    }

    fn call(&mut self, id: &str, method: &str, params: Value) -> Value {
        self.send(id, method, params);
        self.response()
    }

    fn negotiate(&mut self) {
        assert_eq!(
            self.call("hello", "hello", json!({"versions":[1],"client":"vscode"}))["ok"],
            true
        );
    }

    fn kill(mut self) {
        self.child.kill().unwrap();
        self.child.wait().unwrap();
    }
}

fn fixture(name: &str) -> PathBuf {
    let nonce = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();
    let root =
        std::env::temp_dir().join(format!("bedit-ide-{name}-{}-{nonce}", std::process::id()));
    fs::create_dir_all(root.join("home")).unwrap();
    fs::create_dir_all(root.join("work")).unwrap();
    root
}

fn content(bytes: &[u8]) -> Value {
    json!({
        "encoding":"base64",
        "data":base64::engine::general_purpose::STANDARD.encode(bytes)
    })
}

fn wait_for(path: &Path) {
    let deadline = Instant::now() + Duration::from_secs(10);
    while !path.exists() {
        assert!(
            Instant::now() < deadline,
            "barrier was not reached: {}",
            path.display()
        );
        std::thread::yield_now();
    }
}

fn retry_and_count(root: &Path, path: &Path, save_id: &str) -> Value {
    let mut agent = Agent::start(root, &[]);
    agent.negotiate();
    assert_eq!(
        agent.call(
            "track",
            "track_existing",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    assert_eq!(
        agent.call(
            "prepare",
            "prepare_save",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    let retry = agent.call(
        "retry",
        "successful_save",
        json!({"path":path,"save_id":save_id,"content":content(b"one\n")}),
    );
    assert_eq!(retry["ok"], true);
    let history = agent.call("history", "history", json!({"path":path}));
    assert_eq!(history["result"].as_array().unwrap().len(), 1);
    assert_eq!(history["result"][0]["revision"], 1);
    assert_eq!(fs::read_dir(root.join("repo/access")).unwrap().count(), 1);
    assert_eq!(fs::read_dir(root.join("repo/backups")).unwrap().count(), 1);
    assert_eq!(fs::read_dir(root.join("repo/edits")).unwrap().count(), 1);
    let key = root
        .join("work")
        .to_string_lossy()
        .trim_start_matches('/')
        .replace('/', "_");
    assert_eq!(
        fs::read_dir(root.join("repo/dirs").join(key))
            .unwrap()
            .filter(|entry| entry.as_ref().unwrap().file_name() != ".branch")
            .count(),
        3
    );
    agent.kill();
    retry
}

#[test]
fn every_durable_publication_stage_recovers_exactly_once() {
    for stage in [
        "before-reservation",
        "after-legacy-reservation",
        "after-reservation",
        "after-publishing",
        "after-backup",
        "after-diff",
        "after-access",
        "after-link-backup",
        "after-link-diff",
        "after-link-access",
        "after-revision",
        "after-committed",
    ] {
        let root = fixture(stage);
        let path = root.join("work/file.txt");
        fs::write(&path, b"one\n").unwrap();
        let marker = root.join("stage.marker");
        let release = root.join("stage.continue");
        let stage_path = Path::new(stage);
        let mut agent = Agent::start(
            &root,
            &[
                ("BEDIT_TEST_IDE_STAGE", stage_path),
                ("BEDIT_TEST_IDE_STAGE_MARKER", &marker),
                ("BEDIT_TEST_IDE_STAGE_CONTINUE", &release),
            ],
        );
        agent.negotiate();
        assert_eq!(
            agent.call(
                "track",
                "track_existing",
                json!({"path":path,"content":content(b"zero\n")})
            )["ok"],
            true
        );
        assert_eq!(
            agent.call(
                "prepare",
                "prepare_save",
                json!({"path":path,"content":content(b"zero\n")})
            )["ok"],
            true
        );
        agent.send(
            "save",
            "successful_save",
            json!({"path":path,"save_id":format!("stage-{stage}"),"content":content(b"one\n")}),
        );
        wait_for(&marker);
        agent.kill();
        assert_eq!(
            retry_and_count(&root, &path, &format!("stage-{stage}"))["result"]["revision"],
            1,
            "stage {stage}"
        );
        assert_eq!(
            retry_and_count(&root, &path, &format!("stage-{stage}"))["result"]["revision"],
            1,
            "second replay at {stage}"
        );
        eprintln!("stage {stage}: revisions [1]");
        fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn changed_preimage_after_reservation_conflicts_without_publication() {
    let root = fixture("changed-preimage");
    let path = root.join("work/file.txt");
    fs::write(&path, b"one\n").unwrap();
    let marker = root.join("stage.marker");
    let release = root.join("stage.continue");
    let mut agent = Agent::start(
        &root,
        &[
            ("BEDIT_TEST_IDE_STAGE", Path::new("after-reservation")),
            ("BEDIT_TEST_IDE_STAGE_MARKER", &marker),
            ("BEDIT_TEST_IDE_STAGE_CONTINUE", &release),
        ],
    );
    agent.negotiate();
    assert_eq!(
        agent.call(
            "track",
            "track_existing",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    assert_eq!(
        agent.call(
            "prepare",
            "prepare_save",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    agent.send(
        "save",
        "successful_save",
        json!({"path":path,"save_id":"changed-preimage","content":content(b"one\n")}),
    );
    wait_for(&marker);
    agent.kill();

    let mut retry = Agent::start(&root, &[]);
    retry.negotiate();
    assert_eq!(
        retry.call(
            "track2",
            "track_existing",
            json!({"path":path,"content":content(b"wrong\n")})
        )["ok"],
        true
    );
    assert_eq!(
        retry.call(
            "prepare2",
            "prepare_save",
            json!({"path":path,"content":content(b"wrong\n")})
        )["ok"],
        true
    );
    let conflict = retry.call(
        "retry",
        "successful_save",
        json!({"path":path,"save_id":"changed-preimage","content":content(b"one\n")}),
    );
    assert_eq!(conflict["error"]["code"], "save_id_conflict");
    assert_eq!(
        retry.call("history", "history", json!({"path":path}))["result"]
            .as_array()
            .unwrap()
            .len(),
        0
    );
    retry.kill();
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn ordinary_stage_failure_is_recoverable() {
    let root = fixture("ordinary-failure");
    let path = root.join("work/file.txt");
    fs::write(&path, b"one\n").unwrap();
    let mut agent = Agent::start(
        &root,
        &[("BEDIT_TEST_IDE_FAIL_STAGE", Path::new("after-access"))],
    );
    agent.negotiate();
    assert_eq!(
        agent.call(
            "track",
            "track_existing",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    assert_eq!(
        agent.call(
            "prepare",
            "prepare_save",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    assert_eq!(
        agent.call(
            "save",
            "successful_save",
            json!({"path":path,"save_id":"ordinary-failure","content":content(b"one\n")})
        )["error"]["code"],
        "publication_failed"
    );
    agent.kill();
    assert_eq!(
        retry_and_count(&root, &path, "ordinary-failure")["result"]["revision"],
        1
    );
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn second_process_recovers_in_progress_identity_after_owner_dies() {
    let root = fixture("concurrent-recovery");
    let path = root.join("work/file.txt");
    fs::write(&path, b"one\n").unwrap();
    let marker = root.join("stage.marker");
    let release = root.join("stage.continue");
    let mut owner = Agent::start(
        &root,
        &[
            ("BEDIT_TEST_IDE_STAGE", Path::new("after-reservation")),
            ("BEDIT_TEST_IDE_STAGE_MARKER", &marker),
            ("BEDIT_TEST_IDE_STAGE_CONTINUE", &release),
        ],
    );
    owner.negotiate();
    assert_eq!(
        owner.call(
            "track",
            "track_existing",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    assert_eq!(
        owner.call(
            "prepare",
            "prepare_save",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    owner.send(
        "save",
        "successful_save",
        json!({"path":path,"save_id":"concurrent-recovery","content":content(b"one\n")}),
    );
    wait_for(&marker);

    let mut recovery = Agent::start(&root, &[]);
    recovery.negotiate();
    assert_eq!(
        recovery.call(
            "track2",
            "track_existing",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    assert_eq!(
        recovery.call(
            "prepare2",
            "prepare_save",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    recovery.send(
        "retry",
        "successful_save",
        json!({"path":path,"save_id":"concurrent-recovery","content":content(b"one\n")}),
    );
    owner.kill();
    let result = recovery.response();
    assert_eq!(result["ok"], true);
    assert_eq!(result["result"]["revision"], 1);
    assert_eq!(
        recovery.call("history", "history", json!({"path":path}))["result"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    recovery.kill();
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn kill_before_publication_retries_reserved_revision_once() {
    let root = fixture("before-publication");
    let path = root.join("work/file.txt");
    fs::write(&path, b"one\n").unwrap();
    let marker = root.join("before.marker");
    let release = root.join("before.continue");
    let mut agent = Agent::start(
        &root,
        &[
            ("BEDIT_TEST_IDE_BEFORE_PUBLICATION_MARKER", &marker),
            ("BEDIT_TEST_IDE_BEFORE_PUBLICATION_CONTINUE", &release),
        ],
    );
    agent.negotiate();
    assert_eq!(
        agent.call(
            "track",
            "track_existing",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    assert_eq!(
        agent.call(
            "prepare",
            "prepare_save",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    agent.send(
        "save",
        "successful_save",
        json!({"path":path,"save_id":"before-save","content":content(b"one\n")}),
    );
    wait_for(&marker);
    agent.kill();
    assert_eq!(
        retry_and_count(&root, &path, "before-save")["result"]["revision"],
        1
    );
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn kill_after_publication_before_ack_replays_exact_revision_once() {
    let root = fixture("after-publication");
    let path = root.join("work/file.txt");
    fs::write(&path, b"one\n").unwrap();
    let marker = root.join("after.marker");
    let release = root.join("after.continue");
    let mut agent = Agent::start(
        &root,
        &[
            ("BEDIT_TEST_IDE_AFTER_PUBLICATION_MARKER", &marker),
            ("BEDIT_TEST_IDE_AFTER_PUBLICATION_CONTINUE", &release),
        ],
    );
    agent.negotiate();
    assert_eq!(
        agent.call(
            "track",
            "track_existing",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    assert_eq!(
        agent.call(
            "prepare",
            "prepare_save",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    agent.send(
        "save",
        "successful_save",
        json!({"path":path,"save_id":"after-save","content":content(b"one\n")}),
    );
    wait_for(&marker);
    agent.kill();
    assert_eq!(
        retry_and_count(&root, &path, "after-save")["result"]["revision"],
        1
    );
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn restore_kill_after_commit_before_ack_replays_without_duplicate_mutation() {
    let root = fixture("restore-after-commit");
    let path = root.join("work/file.txt");
    fs::write(&path, b"zero\n").unwrap();
    let mut setup = Agent::start(&root, &[]);
    setup.negotiate();
    assert_eq!(
        setup.call(
            "track",
            "track_existing",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    assert_eq!(
        setup.call(
            "prepare",
            "prepare_save",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    fs::write(&path, b"one\n").unwrap();
    assert_eq!(
        setup.call(
            "save",
            "successful_save",
            json!({"path":path,"save_id":"initial","content":content(b"one\n")})
        )["ok"],
        true
    );
    setup.kill();
    fs::write(&path, b"outside\n").unwrap();

    let marker = root.join("restore.marker");
    let release = root.join("restore.continue");
    let hooks = [
        ("BEDIT_TEST_IDE_AFTER_PUBLICATION_MARKER", marker.as_path()),
        (
            "BEDIT_TEST_IDE_AFTER_PUBLICATION_CONTINUE",
            release.as_path(),
        ),
    ];
    let mut first = Agent::start(&root, &hooks);
    first.negotiate();
    let params = json!({"path":path,"revision":1,"restore_id":"durable-restore","content":content(b"outside\n")});
    first.send("restore", "restore", params.clone());
    wait_for(&marker);
    first.kill();

    let mut retry = Agent::start(&root, &[]);
    retry.negotiate();
    let response = retry.call("retry", "restore", params);
    assert_eq!(response["ok"], true);
    assert_eq!(response["result"]["state"], "recovered");
    assert_eq!(fs::read(&path).unwrap(), b"one\n");
    let history = retry.call("history", "history", json!({"path":path}));
    assert_eq!(history["result"].as_array().unwrap().len(), 3);
    assert_eq!(
        history["result"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|row| row["editor"] == "sync")
            .count(),
        1
    );
    assert_eq!(
        history["result"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|row| row["editor"] == "vscode-restore")
            .count(),
        1
    );
    retry.kill();
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn real_cli_and_ide_processes_publish_unique_complete_revisions() {
    let root = fixture("cli-ide-concurrent");
    let path = root.join("work/file.txt");
    fs::write(&path, b"live\n").unwrap();
    let marker = root.join("ide.marker");
    let release = root.join("ide.continue");
    let mut agent = Agent::start(
        &root,
        &[
            ("BEDIT_TEST_IDE_BEFORE_PUBLICATION_MARKER", &marker),
            ("BEDIT_TEST_IDE_BEFORE_PUBLICATION_CONTINUE", &release),
        ],
    );
    agent.negotiate();
    assert_eq!(
        agent.call(
            "track",
            "track_existing",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    assert_eq!(
        agent.call(
            "prepare",
            "prepare_save",
            json!({"path":path,"content":content(b"zero\n")})
        )["ok"],
        true
    );
    agent.send(
        "save",
        "successful_save",
        json!({"path":path,"save_id":"ide-concurrent","content":content(b"ide\n")}),
    );
    wait_for(&marker);

    let editor = root.join("fake-editor");
    let editor_marker = root.join("editor.marker");
    fs::write(
        &editor,
        format!(
            "#!/bin/sh\nfor target do :; done\nprintf 'cli\\n' > \"$target\"\nprintf ready > {}\n",
            editor_marker.display()
        ),
    )
    .unwrap();
    fs::set_permissions(&editor, fs::Permissions::from_mode(0o700)).unwrap();
    let mut cli = Command::new(env!("CARGO_BIN_EXE_bvi-rust"))
        .arg(&path)
        .env("HOME", root.join("home"))
        .env("BEDIT_HOME", root.join("repo"))
        .env("BEDIT_EDITOR", &editor)
        .env("BEDIT_SPLASH_MS", "0")
        .stdout(Stdio::null())
        .stderr(Stdio::inherit())
        .spawn()
        .unwrap();
    wait_for(&editor_marker);
    fs::write(&release, b"continue\n").unwrap();
    assert_eq!(agent.response()["result"]["revision"], 1);
    assert!(cli.wait().unwrap().success());
    agent.kill();

    let mut inspect = Agent::start(&root, &[]);
    inspect.negotiate();
    let history = inspect.call("history", "history", json!({"path":path}));
    let revisions = history["result"].as_array().unwrap();
    assert_eq!(revisions.len(), 2);
    assert_eq!(
        revisions
            .iter()
            .map(|row| row["revision"].as_u64().unwrap())
            .collect::<Vec<_>>(),
        vec![1, 2]
    );
    let mut rendered = Vec::new();
    for number in [1, 2] {
        let read = inspect.call(
            &format!("read-{number}"),
            "revision_read",
            json!({"path":path,"revision":number}),
        );
        rendered.push(
            base64::engine::general_purpose::STANDARD
                .decode(read["result"]["content"].as_str().unwrap())
                .unwrap(),
        );
    }
    assert_eq!(rendered, vec![b"ide\n".to_vec(), b"cli\n".to_vec()]);
    inspect.kill();
    fs::remove_dir_all(root).unwrap();
}
