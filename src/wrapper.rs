use crate::config::Config;
use crate::mutation;
use crate::store::Store;
use std::env;
use std::fs;
use std::io::{self, IsTerminal};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitStatus};
use std::sync::atomic::{AtomicI32, Ordering};
use std::thread;
use std::time::Duration;

pub struct WrapperSpec {
    pub wrapper: &'static str,
    pub editor: &'static str,
}

static CHILD_PID: AtomicI32 = AtomicI32::new(0);
static RECEIVED_SIGNAL: AtomicI32 = AtomicI32::new(0);

extern "C" fn forward_signal(signal: libc::c_int) {
    RECEIVED_SIGNAL.store(signal, Ordering::SeqCst);
    let child = CHILD_PID.load(Ordering::SeqCst);
    if child > 0 {
        unsafe {
            libc::kill(child, signal);
        }
    }
}

struct Track {
    path: PathBuf,
    leaf: String,
    baseline: Vec<u8>,
    observed: Option<Vec<u8>>,
    seen_any: bool,
}

struct TerminalState(Option<libc::termios>);

impl TerminalState {
    fn capture(interactive: bool) -> Self {
        if !interactive {
            return Self(None);
        }
        let mut state = std::mem::MaybeUninit::<libc::termios>::uninit();
        let result = unsafe { libc::tcgetattr(libc::STDIN_FILENO, state.as_mut_ptr()) };
        if result == 0 {
            Self(Some(unsafe { state.assume_init() }))
        } else {
            Self(None)
        }
    }

    fn restore(&self) {
        if let Some(state) = &self.0 {
            unsafe {
                libc::tcsetattr(libc::STDIN_FILENO, libc::TCSANOW, state);
            }
        }
    }
}

impl Drop for TerminalState {
    fn drop(&mut self) {
        self.restore();
    }
}

pub fn main(spec: WrapperSpec, args: Vec<String>) -> i32 {
    match run(spec, args) {
        Ok(code) => code,
        Err(error) => {
            eprintln!("{error}");
            255
        }
    }
}

fn run(spec: WrapperSpec, args: Vec<String>) -> io::Result<i32> {
    let config = Config::from_environment()?;
    for path in [
        &config.access,
        &config.backups,
        &config.edits,
        &config.dirs,
        &config.tags,
    ] {
        fs::create_dir_all(path)?;
    }
    let store = Store::new(config);
    let editor = env::var("BEDIT_EDITOR")
        .or_else(|_| env::var("EDITOR"))
        .unwrap_or_else(|_| spec.editor.to_owned());
    let mut tracks = collect_tracks(&store, &spec, &args)?;
    let interactive = io::stdin().is_terminal() && io::stdout().is_terminal();
    let terminal = TerminalState::capture(interactive);
    if interactive {
        splash(true);
    }

    install_signal_forwarding();
    RECEIVED_SIGNAL.store(0, Ordering::SeqCst);
    let mut child = Command::new(&editor).args(&args).spawn()?;
    CHILD_PID.store(child.id() as i32, Ordering::SeqCst);
    let interval = poll_interval();
    let status = 'session: loop {
        match child.try_wait() {
            Ok(Some(status)) => break Ok(status),
            Ok(None) => {}
            Err(error) => break Err(error),
        }
        for track in &mut tracks {
            if let Err(error) = poll_track(&store, track, &editor, false, interval) {
                break 'session Err(error);
            }
        }
        thread::sleep(interval);
    };

    let status = match status {
        Ok(status) => status,
        Err(error) => {
            let _ = child.kill();
            let _ = child.wait();
            CHILD_PID.store(0, Ordering::SeqCst);
            return Err(error);
        }
    };

    CHILD_PID.store(0, Ordering::SeqCst);
    terminal.restore();
    if interactive {
        banner();
    }
    for track in &mut tracks {
        poll_track(&store, track, &editor, true, interval)?;
    }
    let signal = RECEIVED_SIGNAL.swap(0, Ordering::SeqCst);
    if signal > 0 {
        Ok(128 + signal)
    } else {
        Ok(editor_exit_code(status))
    }
}

fn install_signal_forwarding() {
    unsafe {
        let handler = forward_signal as *const () as libc::sighandler_t;
        libc::signal(libc::SIGINT, handler);
        libc::signal(libc::SIGTERM, handler);
        libc::signal(libc::SIGHUP, handler);
    }
}

fn collect_tracks(store: &Store, spec: &WrapperSpec, args: &[String]) -> io::Result<Vec<Track>> {
    let mut result = Vec::new();
    let mut consume_next = false;
    for arg in args {
        if consume_next {
            consume_next = false;
            continue;
        }
        if arg == "--" || arg.starts_with('+') {
            continue;
        }
        if option_takes_value(spec, arg) {
            consume_next = true;
            continue;
        }
        if arg.starts_with('-') {
            continue;
        }
        let path = absolute_local(arg)?;
        let leaf = path
            .file_name()
            .and_then(|v| v.to_str())
            .unwrap_or_default()
            .to_owned();
        if path.is_dir() || excluded(store, &path, &leaf) {
            continue;
        }
        if !path.exists() {
            fs::File::create(&path)?;
        }
        if !path.is_file() {
            continue;
        }
        let baseline = fs::read(&path)?;
        result.push(Track {
            path,
            leaf,
            observed: Some(baseline.clone()),
            baseline,
            seen_any: false,
        });
    }
    Ok(result)
}

fn poll_track(
    store: &Store,
    track: &mut Track,
    editor: &str,
    final_flush: bool,
    interval: Duration,
) -> io::Result<()> {
    let Ok(first) = fs::read(&track.path) else {
        return Ok(());
    };
    if !final_flush && track.observed.as_ref() == Some(&first) {
        return Ok(());
    }
    let current = if final_flush {
        first
    } else {
        thread::sleep(interval);
        let Ok(second) = fs::read(&track.path) else {
            return Ok(());
        };
        if second != first {
            track.observed = Some(second);
            return Ok(());
        }
        second
    };
    track.observed = Some(current.clone());
    if current != track.baseline {
        print_diff_tail(store, track, &current);
        let created =
            mutation::create_revision(store, &track.path, editor, &track.baseline, &current)?;
        if created.backup_only_fallback {
            println!(
                "bedit: warning: diff failed for {}; saved backup-only revision {}",
                track.leaf, created.number
            );
        } else {
            println!(
                "bedit: accessed and edited {}, revision {}",
                track.leaf, created.number
            );
        }
        track.baseline = current;
        track.seen_any = true;
    } else if final_flush && !track.seen_any && store.config().keep_backup_if_no_edit {
        let created =
            mutation::create_revision(store, &track.path, editor, &track.baseline, &current)?;
        println!(
            "bedit: accessed but didn't edit {}, revision {}",
            track.leaf, created.number
        );
        track.seen_any = true;
    }
    Ok(())
}

fn print_diff_tail(store: &Store, track: &Track, current: &[u8]) {
    let root = &store.config().root;
    let left = root.join(format!(".wrapper-diff-left-{}", std::process::id()));
    let right = root.join(format!(".wrapper-diff-right-{}", std::process::id()));
    if fs::write(&left, &track.baseline).is_err() || fs::write(&right, current).is_err() {
        return;
    }
    if let Ok(output) = Command::new("diff")
        .args(["-u", "--"])
        .arg(&left)
        .arg(&right)
        .output()
    {
        if matches!(output.status.code(), Some(0 | 1)) {
            let text = String::from_utf8_lossy(&output.stdout);
            let lines: Vec<_> = text.lines().collect();
            let start = lines.len().saturating_sub(store.config().diff_tail_lines);
            for line in &lines[start..] {
                println!("{line}");
            }
        }
    }
    let _ = fs::remove_file(left);
    let _ = fs::remove_file(right);
}

fn option_takes_value(spec: &WrapperSpec, arg: &str) -> bool {
    matches!(
        arg,
        "-t" | "-T" | "-u" | "-U" | "-i" | "-p" | "-c" | "-S" | "-o" | "-O"
    ) || (spec.wrapper == "bemacs" && matches!(arg, "--eval" | "--execute"))
}

fn absolute_local(arg: &str) -> io::Result<PathBuf> {
    let path = Path::new(arg);
    let full = if path.is_absolute() {
        path.to_path_buf()
    } else {
        env::current_dir()?.join(path)
    };
    let parent = full.parent().unwrap_or(Path::new("."));
    let parent = fs::canonicalize(parent).unwrap_or_else(|_| parent.to_path_buf());
    Ok(parent.join(full.file_name().unwrap_or_default()))
}

fn excluded(store: &Store, path: &Path, leaf: &str) -> bool {
    if path.starts_with(&store.config().root) {
        return true;
    }
    store
        .config()
        .exclude
        .split(',')
        .map(str::trim)
        .filter(|v| !v.is_empty())
        .any(|pattern| wildcard(pattern, &path.to_string_lossy()) || wildcard(pattern, leaf))
}

fn wildcard(pattern: &str, value: &str) -> bool {
    if let Some((left, right)) = pattern.split_once('*') {
        value.starts_with(left) && value.ends_with(right)
    } else {
        pattern == value
    }
}

fn poll_interval() -> Duration {
    env::var("BEDIT_POLL_SECS")
        .ok()
        .and_then(|v| v.parse::<f64>().ok())
        .filter(|v| v.is_finite() && *v >= 0.0)
        .map(Duration::from_secs_f64)
        .unwrap_or(Duration::from_millis(20))
}

fn splash(delay: bool) {
    banner();
    if delay {
        let millis = env::var("BEDIT_SPLASH_MS")
            .ok()
            .and_then(|v| v.parse().ok())
            .unwrap_or(3000);
        thread::sleep(Duration::from_millis(millis));
    }
}

fn banner() {
    println!("\x1b[1;36mBedit — edits backed up by Bedit\x1b[0m");
}

fn editor_exit_code(status: ExitStatus) -> i32 {
    status.code().unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn target_option_values_match_active_wrappers() {
        let vi = WrapperSpec {
            wrapper: "bvi",
            editor: "vi",
        };
        let emacs = WrapperSpec {
            wrapper: "bemacs",
            editor: "emacs",
        };
        assert!(option_takes_value(&vi, "-c"));
        assert!(option_takes_value(&vi, "-O"));
        assert!(!option_takes_value(&vi, "-x"));
        assert!(option_takes_value(&emacs, "--eval"));
        assert!(option_takes_value(&emacs, "--execute"));
    }

    #[test]
    fn exclusion_wildcards_match_legacy_patterns() {
        assert!(wildcard("*.log", "app.log"));
        assert!(!wildcard("*.log", "app.txt"));
    }
}
