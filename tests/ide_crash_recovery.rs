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
    agent.kill();
    retry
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
