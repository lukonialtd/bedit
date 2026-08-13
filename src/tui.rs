use crate::config::Config;
use crate::mutation;
use crate::store::{Revision, Store};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io;
use std::io::IsTerminal;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Panel {
    Files,
    History,
    Diff,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Mode {
    Main,
    Help,
    SearchInput,
    SearchResults,
    Inspect,
    TagInput,
    ConfirmRestore,
    Activity,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchResult {
    pub path: PathBuf,
    pub revision: u64,
    pub matches: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TreeNode {
    pub path: PathBuf,
    pub label: String,
    pub directory: bool,
    pub depth: usize,
}

pub struct App {
    pub files: Vec<PathBuf>,
    pub revisions: Vec<Revision>,
    pub file_index: usize,
    pub tree: Vec<TreeNode>,
    pub tree_index: usize,
    pub expanded: BTreeSet<PathBuf>,
    pub revision_index: usize,
    pub panel: Panel,
    pub mode: Mode,
    pub marked_revision: Option<u64>,
    pub compare_current: bool,
    pub diff: String,
    pub diff_scroll: u16,
    pub inspect: String,
    pub inspect_scroll: u16,
    pub input: String,
    pub search_results: Vec<SearchResult>,
    pub search_index: usize,
    pub activity: Vec<Revision>,
    pub activity_index: usize,
    pub status: String,
    pub quit: bool,
    pub restore_rendered: bool,
}

impl App {
    pub fn load(store: &Store) -> io::Result<Self> {
        let all = store.revisions()?;
        let mut files: Vec<_> = all.iter().map(|r| r.access.path.clone()).collect();
        files.sort();
        files.dedup();
        let expanded = files
            .iter()
            .filter_map(|path| path.parent().map(Path::to_path_buf))
            .collect();
        let mut app = Self {
            files,
            revisions: Vec::new(),
            file_index: 0,
            tree: Vec::new(),
            tree_index: 0,
            expanded,
            revision_index: 0,
            panel: Panel::Files,
            mode: Mode::Main,
            marked_revision: None,
            compare_current: true,
            diff: String::new(),
            diff_scroll: 0,
            inspect: String::new(),
            inspect_scroll: 0,
            input: String::new(),
            search_results: Vec::new(),
            search_index: 0,
            activity: Vec::new(),
            activity_index: 0,
            status: "Ready".into(),
            quit: false,
            restore_rendered: true,
        };
        app.refresh(store)?;
        Ok(app)
    }

    pub fn selected_file(&self) -> Option<&Path> {
        self.files.get(self.file_index).map(PathBuf::as_path)
    }
    pub fn selected_revision(&self) -> Option<&Revision> {
        self.revisions.get(self.revision_index)
    }
    pub fn selected_tree(&self) -> Option<&TreeNode> {
        self.tree.get(self.tree_index)
    }

    pub fn refresh(&mut self, store: &Store) -> io::Result<()> {
        let selected_path = self.selected_file().map(Path::to_path_buf);
        let selected_number = self.selected_revision().map(|r| r.number);
        let all = store.revisions()?;
        self.files = all.iter().map(|r| r.access.path.clone()).collect();
        self.files.sort();
        self.files.dedup();
        if let Some(path) = selected_path {
            self.file_index = self.files.iter().position(|p| *p == path).unwrap_or(0);
        }
        self.rebuild_tree();
        if let Some(path) = self.files.get(self.file_index) {
            self.tree_index = self
                .tree
                .iter()
                .position(|node| !node.directory && node.path == *path)
                .unwrap_or(0);
        }
        self.revisions = self
            .selected_file()
            .map(|path| {
                all.iter()
                    .filter(|r| r.access.path == path)
                    .cloned()
                    .collect()
            })
            .unwrap_or_default();
        self.revisions
            .sort_by_key(|revision| std::cmp::Reverse(revision.number));
        if let Some(number) = selected_number {
            self.revision_index = self
                .revisions
                .iter()
                .position(|r| r.number == number)
                .unwrap_or(0);
        }
        self.activity = all;
        self.activity.sort_by(|a, b| {
            b.access
                .epoch
                .cmp(&a.access.epoch)
                .then(b.number.cmp(&a.number))
        });
        self.update_diff(store)
    }

    pub fn move_down(&mut self, store: &Store) -> io::Result<()> {
        match self.mode {
            Mode::SearchResults => {
                self.search_index = next(self.search_index, self.search_results.len())
            }
            Mode::Activity => self.activity_index = next(self.activity_index, self.activity.len()),
            Mode::Inspect => self.inspect_scroll = self.inspect_scroll.saturating_add(1),
            Mode::Main => match self.panel {
                Panel::Files => {
                    self.tree_index = next(self.tree_index, self.tree.len());
                    self.select_tree_file(store)?;
                }
                Panel::History => {
                    self.revision_index = next(self.revision_index, self.revisions.len());
                    self.update_diff(store)?;
                }
                Panel::Diff => self.diff_scroll = self.diff_scroll.saturating_add(1),
            },
            _ => {}
        }
        Ok(())
    }
    pub fn move_up(&mut self, store: &Store) -> io::Result<()> {
        match self.mode {
            Mode::SearchResults => self.search_index = self.search_index.saturating_sub(1),
            Mode::Activity => self.activity_index = self.activity_index.saturating_sub(1),
            Mode::Inspect => self.inspect_scroll = self.inspect_scroll.saturating_sub(1),
            Mode::Main => match self.panel {
                Panel::Files => {
                    self.tree_index = self.tree_index.saturating_sub(1);
                    self.select_tree_file(store)?;
                }
                Panel::History => {
                    self.revision_index = self.revision_index.saturating_sub(1);
                    self.update_diff(store)?;
                }
                Panel::Diff => self.diff_scroll = self.diff_scroll.saturating_sub(1),
            },
            _ => {}
        }
        Ok(())
    }
    pub fn update_diff(&mut self, store: &Store) -> io::Result<()> {
        self.diff_scroll = 0;
        let Some(right) = self.selected_revision() else {
            self.diff.clear();
            return Ok(());
        };
        let left_number = self.marked_revision.unwrap_or(right.number);
        let Some(left) = self.revisions.iter().find(|r| r.number == left_number) else {
            self.diff.clear();
            return Ok(());
        };
        let left_bytes = store.render(left)?;
        let right_bytes = if self.compare_current {
            fs::read(&right.access.path).unwrap_or_default()
        } else {
            store.render(right)?
        };
        self.diff = unified_diff(
            &left_bytes,
            &right_bytes,
            &format!("rev {left_number}"),
            if self.compare_current {
                "current".into()
            } else {
                format!("rev {}", right.number)
            },
        )?;
        Ok(())
    }
    pub fn mark_diff(&mut self, store: &Store) -> io::Result<()> {
        if let Some(n) = self.selected_revision().map(|r| r.number) {
            if self.marked_revision.is_some() {
                self.compare_current = false;
            } else {
                self.marked_revision = Some(n);
            }
            self.update_diff(store)?;
        }
        Ok(())
    }
    pub fn compare_to_current(&mut self, store: &Store) -> io::Result<()> {
        self.compare_current = true;
        self.update_diff(store)
    }
    pub fn inspect_selected(&mut self, store: &Store) -> io::Result<()> {
        if let Some(r) = self.selected_revision() {
            self.inspect = String::from_utf8_lossy(&store.render(r)?).into_owned();
            self.inspect_scroll = 0;
            self.mode = Mode::Inspect;
        }
        Ok(())
    }
    pub fn search(&mut self, store: &Store) -> io::Result<()> {
        let needle = self.input.clone();
        self.search_results.clear();
        if needle.is_empty() {
            self.status = "Search cannot be empty".into();
            return Ok(());
        }
        let mut grouped = BTreeMap::new();
        for r in store.revisions()? {
            let mut count = fs::read_to_string(&r.backup)
                .unwrap_or_default()
                .matches(&needle)
                .count();
            if let Some(diff) = &r.diff {
                count += fs::read_to_string(diff)
                    .unwrap_or_default()
                    .matches(&needle)
                    .count();
            }
            if count > 0 {
                grouped.insert((r.access.path.clone(), r.number), count);
            }
        }
        self.search_results = grouped
            .into_iter()
            .map(|((path, revision), matches)| SearchResult {
                path,
                revision,
                matches,
            })
            .collect();
        self.search_index = 0;
        self.mode = Mode::SearchResults;
        Ok(())
    }
    pub fn jump_search(&mut self, store: &Store) -> io::Result<()> {
        if let Some(hit) = self.search_results.get(self.search_index).cloned() {
            self.file_index = self.files.iter().position(|p| *p == hit.path).unwrap_or(0);
            self.refresh(store)?;
            self.revision_index = self
                .revisions
                .iter()
                .position(|r| r.number == hit.revision)
                .unwrap_or(0);
            self.mode = Mode::Inspect;
            self.inspect_selected(store)?;
        }
        Ok(())
    }
    pub fn jump_activity(&mut self, store: &Store) -> io::Result<()> {
        if let Some(hit) = self.activity.get(self.activity_index).cloned() {
            self.file_index = self
                .files
                .iter()
                .position(|p| *p == hit.access.path)
                .unwrap_or(0);
            self.refresh(store)?;
            self.revision_index = self
                .revisions
                .iter()
                .position(|r| r.number == hit.number)
                .unwrap_or(0);
            self.mode = Mode::Main;
            self.panel = Panel::History;
            self.update_diff(store)?;
        }
        Ok(())
    }
    pub fn tag(&mut self, store: &Store) -> io::Result<()> {
        let text = self.input.trim();
        if text.is_empty() {
            self.status = "Tag cannot be empty".into();
            return Ok(());
        }
        if let Some(r) = self.selected_revision() {
            mutation::write_tag(store, r, text)?;
        }
        self.input.clear();
        self.mode = Mode::Main;
        self.status = "Tag saved".into();
        self.refresh(store)
    }
    fn rebuild_tree(&mut self) {
        let mut groups: BTreeMap<PathBuf, Vec<PathBuf>> = BTreeMap::new();
        for file in &self.files {
            groups
                .entry(file.parent().unwrap_or(Path::new("/")).to_path_buf())
                .or_default()
                .push(file.clone());
        }
        self.tree.clear();
        for (parent, files) in groups {
            let label = parent
                .strip_prefix(std::env::current_dir().unwrap_or_default())
                .unwrap_or(&parent)
                .display()
                .to_string();
            self.tree.push(TreeNode {
                path: parent.clone(),
                label: if label.is_empty() {
                    "./".into()
                } else {
                    format!("{label}/")
                },
                directory: true,
                depth: 0,
            });
            if self.expanded.contains(&parent) {
                for file in files {
                    self.tree.push(TreeNode {
                        label: file
                            .file_name()
                            .unwrap_or_default()
                            .to_string_lossy()
                            .into_owned(),
                        path: file,
                        directory: false,
                        depth: 1,
                    });
                }
            }
        }
    }
    fn select_tree_file(&mut self, store: &Store) -> io::Result<()> {
        if let Some(node) = self.selected_tree() {
            if !node.directory {
                let path = node.path.clone();
                self.file_index = self.files.iter().position(|p| *p == path).unwrap_or(0);
                self.revision_index = 0;
                self.refresh(store)?;
            }
        }
        Ok(())
    }
    pub fn toggle_tree(&mut self, expand: bool) {
        let Some(node) = self.selected_tree().cloned() else {
            return;
        };
        let directory = if node.directory {
            node.path
        } else {
            node.path.parent().unwrap_or(Path::new("/")).to_path_buf()
        };
        if expand {
            self.expanded.insert(directory.clone());
        } else {
            self.expanded.remove(&directory);
        }
        self.rebuild_tree();
        self.tree_index = self
            .tree
            .iter()
            .position(|n| n.path == directory)
            .unwrap_or(0);
    }
    pub fn restore(&mut self, store: &Store) -> io::Result<()> {
        if let Some(r) = self.selected_revision().cloned() {
            let label = if self.restore_rendered {
                "goto"
            } else {
                "restore-backup"
            };
            let made = mutation::restore_revision(store, &r, self.restore_rendered, label)?;
            self.status = format!("Restored revision {} as revision {}", r.number, made.number);
            self.mode = Mode::Main;
            self.refresh(store)?;
        }
        Ok(())
    }
}

fn next(index: usize, len: usize) -> usize {
    if len == 0 {
        0
    } else {
        (index + 1).min(len - 1)
    }
}
fn unified_diff(
    left: &[u8],
    right: &[u8],
    left_label: &str,
    right_label: String,
) -> io::Result<String> {
    use std::process::Command;
    use std::time::{SystemTime, UNIX_EPOCH};
    let dir = std::env::temp_dir().join(format!(
        "bedit-tui-diff-{}-{}",
        std::process::id(),
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos()
    ));
    fs::create_dir(&dir)?;
    let a = dir.join("a");
    let b = dir.join("b");
    fs::write(&a, left)?;
    fs::write(&b, right)?;
    let out = Command::new("diff")
        .args(["-u", "--"])
        .arg(&a)
        .arg(&b)
        .output();
    let _ = fs::remove_dir_all(&dir);
    let out = out?;
    if out.status.code().is_some_and(|c| c > 1) {
        return Err(io::Error::other("diff failed"));
    }
    let mut text = String::from_utf8_lossy(&out.stdout).into_owned();
    let mut lines = text.lines();
    let _ = lines.next();
    let _ = lines.next();
    let rest = lines.collect::<Vec<_>>().join("\n");
    text = format!("--- {left_label}\n+++ {right_label}\n{rest}");
    Ok(text)
}

pub fn main() -> i32 {
    match run() {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("bedit: {e}");
            255
        }
    }
}

struct TerminalGuard {
    active: bool,
}
impl TerminalGuard {
    fn enter() -> io::Result<Self> {
        crossterm::terminal::enable_raw_mode()?;
        crossterm::execute!(
            io::stdout(),
            crossterm::terminal::EnterAlternateScreen,
            crossterm::cursor::Hide
        )?;
        Ok(Self { active: true })
    }
    fn leave(&mut self) -> io::Result<()> {
        if self.active {
            crossterm::terminal::disable_raw_mode()?;
            crossterm::execute!(
                io::stdout(),
                crossterm::terminal::LeaveAlternateScreen,
                crossterm::cursor::Show
            )?;
            self.active = false;
        }
        Ok(())
    }
    fn resume(&mut self) -> io::Result<()> {
        if !self.active {
            crossterm::terminal::enable_raw_mode()?;
            crossterm::execute!(
                io::stdout(),
                crossterm::terminal::EnterAlternateScreen,
                crossterm::cursor::Hide
            )?;
            self.active = true;
        }
        Ok(())
    }
}
impl Drop for TerminalGuard {
    fn drop(&mut self) {
        let _ = self.leave();
    }
}

fn run() -> io::Result<()> {
    if !io::stdin().is_terminal() || !io::stdout().is_terminal() {
        return Err(io::Error::other("interactive terminal required"));
    }
    let config = Config::from_environment()?;
    for p in [
        &config.access,
        &config.backups,
        &config.edits,
        &config.dirs,
        &config.tags,
    ] {
        config.create_dir_all(p)?;
    }
    let store = Store::new(config);
    let mut app = App::load(&store)?;
    let mut guard = TerminalGuard::enter()?;
    let backend = ratatui::backend::CrosstermBackend::new(io::stdout());
    let mut terminal = ratatui::Terminal::new(backend)?;
    while !app.quit {
        terminal.draw(|frame| draw(frame, &app))?;
        if let crossterm::event::Event::Key(key) = crossterm::event::read()? {
            if key.kind == crossterm::event::KeyEventKind::Press {
                if key
                    .modifiers
                    .contains(crossterm::event::KeyModifiers::CONTROL)
                    && key.code == crossterm::event::KeyCode::Char('c')
                {
                    app.quit = true;
                    continue;
                }
                if let Err(error) = handle_key(&mut app, &store, key.code, &mut guard) {
                    record_error(&mut app, &error);
                }
            }
        }
    }
    guard.leave()
}

fn record_error(app: &mut App, error: &io::Error) {
    app.status = format!("Error: {error}");
    app.mode = Mode::Main;
}

fn handle_key(
    app: &mut App,
    store: &Store,
    key: crossterm::event::KeyCode,
    guard: &mut TerminalGuard,
) -> io::Result<()> {
    use crossterm::event::KeyCode::*;
    if matches!(app.mode, Mode::SearchInput | Mode::TagInput) {
        match key {
            Esc => {
                app.input.clear();
                app.mode = Mode::Main
            }
            Enter => {
                if app.mode == Mode::SearchInput {
                    app.search(store)?
                } else {
                    app.tag(store)?
                }
            }
            Backspace => {
                app.input.pop();
            }
            Char(c) => app.input.push(c),
            _ => {}
        }
        return Ok(());
    }
    if app.mode == Mode::ConfirmRestore {
        match key {
            Enter | Char('y') => app.restore(store)?,
            Esc | Char('n') => {
                app.mode = Mode::Main;
                app.status = "Cancelled".into()
            }
            _ => {}
        }
        return Ok(());
    }
    match key {
        Char('q') => {
            if app.mode == Mode::Main {
                app.quit = true
            } else {
                app.mode = Mode::Main
            }
        }
        Esc => app.mode = Mode::Main,
        Up | Char('k') => app.move_up(store)?,
        Down | Char('j') => app.move_down(store)?,
        Left | Char('h') => {
            if app.panel == Panel::Files {
                app.toggle_tree(false)
            } else {
                app.panel = match app.panel {
                    Panel::Diff => Panel::History,
                    _ => Panel::Files,
                }
            }
        }
        Right | Char('l') => {
            if app.panel == Panel::Files && app.selected_tree().is_some_and(|n| n.directory) {
                app.toggle_tree(true)
            } else {
                app.panel = match app.panel {
                    Panel::Files => Panel::History,
                    _ => Panel::Diff,
                }
            }
        }
        Enter => match app.mode {
            Mode::SearchResults => app.jump_search(store)?,
            Mode::Activity => app.jump_activity(store)?,
            Mode::Main => {
                if app.panel == Panel::Files && app.selected_tree().is_some_and(|n| n.directory) {
                    let expand = app
                        .selected_tree()
                        .is_some_and(|n| !app.expanded.contains(&n.path));
                    app.toggle_tree(expand)
                } else {
                    app.inspect_selected(store)?
                }
            }
            _ => {}
        },
        Char('d') => app.mark_diff(store)?,
        Char('c') => app.compare_to_current(store)?,
        Char('/') => {
            app.input.clear();
            app.mode = Mode::SearchInput
        }
        Char('t') => {
            app.input.clear();
            app.mode = Mode::TagInput
        }
        Char('H') => app.mode = Mode::Activity,
        Char('?') => app.mode = Mode::Help,
        Char('r') => {
            app.restore_rendered = false;
            app.mode = Mode::ConfirmRestore
        }
        Char('g') => {
            app.restore_rendered = true;
            app.mode = Mode::ConfirmRestore
        }
        Char('e') => open_editor(app, store, guard)?,
        PageDown => app.diff_scroll = app.diff_scroll.saturating_add(10),
        PageUp => app.diff_scroll = app.diff_scroll.saturating_sub(10),
        _ => {}
    }
    Ok(())
}

fn open_editor(app: &mut App, store: &Store, guard: &mut TerminalGuard) -> io::Result<()> {
    let Some(path) = app.selected_file().map(Path::to_path_buf) else {
        return Ok(());
    };
    guard.leave()?;
    let code = crate::wrapper::main(
        crate::wrapper::WrapperSpec {
            editor: "vi",
            wrapper: "bvi",
        },
        vec![path.display().to_string()],
    );
    guard.resume()?;
    app.status = format!("Editor exited with status {code}");
    app.refresh(store)
}

fn draw(frame: &mut ratatui::Frame, app: &App) {
    use ratatui::{
        layout::{Constraint, Direction, Layout},
        style::{Color, Modifier, Style},
        text::{Line, Span},
        widgets::{Block, Borders, Clear, List, ListItem, ListState, Paragraph, Wrap},
    };
    let area = frame.area();
    if area.width < 50 || area.height < 14 {
        frame.render_widget(
            Paragraph::new("Bedit needs at least 50 columns × 14 rows\nResize terminal or press q")
                .block(Block::default().title(" Bedit ").borders(Borders::ALL))
                .wrap(Wrap { trim: true }),
            area,
        );
        return;
    }
    let outer = Layout::default()
        .direction(Direction::Vertical)
        .constraints([
            Constraint::Length(2),
            Constraint::Min(8),
            Constraint::Length(6),
            Constraint::Length(2),
        ])
        .split(area);
    frame.render_widget(
        Paragraph::new(format!(
            "{}    Search: /",
            std::env::current_dir().unwrap_or_default().display()
        ))
        .block(Block::default().title(" Bedit ").borders(Borders::BOTTOM)),
        outer[0],
    );
    let top = Layout::default()
        .direction(Direction::Horizontal)
        .constraints([Constraint::Percentage(35), Constraint::Percentage(65)])
        .split(outer[1]);
    let files: Vec<_> = app
        .tree
        .iter()
        .map(|node| {
            ListItem::new(format!(
                "{}{}{}",
                "  ".repeat(node.depth),
                if node.directory {
                    if app.expanded.contains(&node.path) {
                        "▾ "
                    } else {
                        "▸ "
                    }
                } else {
                    "  "
                },
                node.label
            ))
        })
        .collect();
    let mut fs_state =
        ListState::default().with_selected((!files.is_empty()).then_some(app.tree_index));
    frame.render_stateful_widget(
        List::new(files)
            .block(
                Block::default()
                    .title(" FILES ")
                    .borders(Borders::ALL)
                    .border_style(active(app, Panel::Files)),
            )
            .highlight_style(Style::default().bg(Color::Blue)),
        top[0],
        &mut fs_state,
    );
    let history: Vec<_> = app
        .revisions
        .iter()
        .enumerate()
        .map(|(i, r)| {
            let current = if i == 0 { "● current" } else { "●" };
            ListItem::new(format!(
                "{current}  rev {:<4} {} {:<5} {}",
                r.number,
                short_time(r.access.epoch),
                r.access.editor,
                r.tag.as_deref().unwrap_or("")
            ))
        })
        .collect();
    let mut hs =
        ListState::default().with_selected((!history.is_empty()).then_some(app.revision_index));
    frame.render_stateful_widget(
        List::new(history)
            .block(
                Block::default()
                    .title(format!(
                        " HISTORY — {} ",
                        app.selected_file()
                            .and_then(Path::file_name)
                            .unwrap_or_default()
                            .to_string_lossy()
                    ))
                    .borders(Borders::ALL)
                    .border_style(active(app, Panel::History)),
            )
            .highlight_style(
                Style::default()
                    .fg(Color::Yellow)
                    .add_modifier(Modifier::BOLD),
            ),
        top[1],
        &mut hs,
    );
    let diff_lines: Vec<Line> = app
        .diff
        .lines()
        .map(|line| {
            let color = if line.starts_with('+') && !line.starts_with("+++") {
                Color::Green
            } else if line.starts_with('-') && !line.starts_with("---") {
                Color::Red
            } else {
                Color::Gray
            };
            Line::from(Span::styled(line.to_owned(), Style::default().fg(color)))
        })
        .collect();
    let label = match (app.marked_revision, app.compare_current) {
        (Some(n), true) => format!(" DIFF — rev {n} → current "),
        (Some(n), false) => format!(" DIFF — rev {n} → selected "),
        _ => " DIFF ".into(),
    };
    frame.render_widget(
        Paragraph::new(diff_lines)
            .scroll((app.diff_scroll, 0))
            .block(
                Block::default()
                    .title(label)
                    .borders(Borders::ALL)
                    .border_style(active(app, Panel::Diff)),
            ),
        outer[2],
    );
    frame.render_widget(Paragraph::new(format!("{} | ↑↓ navigate  ←→ panels  Enter inspect  d diff  c current  t tag  g goto  r restore  e editor  / search  H activity  ? help  q quit",app.status)),outer[3]);
    if app.mode != Mode::Main {
        let popup = ratatui::layout::Rect {
            x: area.x + 5,
            y: area.y + 3,
            width: area.width - 10,
            height: area.height - 6,
        };
        frame.render_widget(Clear, popup);
        let text = overlay_text(app);
        frame.render_widget(
            Paragraph::new(text)
                .scroll((
                    if app.mode == Mode::Inspect {
                        app.inspect_scroll
                    } else {
                        0
                    },
                    0,
                ))
                .block(
                    Block::default()
                        .title(format!(" {:?} ", app.mode))
                        .borders(Borders::ALL)
                        .style(Style::default().bg(Color::Black)),
                )
                .wrap(Wrap { trim: false }),
            popup,
        );
    }
}
fn active(app: &App, p: Panel) -> ratatui::style::Style {
    if app.panel == p {
        ratatui::style::Style::default().fg(ratatui::style::Color::Cyan)
    } else {
        ratatui::style::Style::default()
    }
}
fn overlay_text(app: &App) -> String {
    match app.mode{Mode::Help=>"↑/↓ or j/k navigate\n←/→ or h/l panels\nEnter inspect/select\nd mark/compare revisions   c compare current\nt tag   g goto rendered state   r restore backup\ne open protected editor   / historical search\nH global activity   Esc back   q quit".into(),Mode::SearchInput=>format!("Search history: {}_",app.input),Mode::TagInput=>format!("Tag selected revision: {}_",app.input),Mode::ConfirmRestore=>format!("{} {} revision {}?\n\nCurrent state will be preserved automatically.\n\nEnter/y confirm   Esc/n cancel",if app.restore_rendered{"Goto"}else{"Restore"},app.selected_file().unwrap_or(Path::new("file")).display(),app.selected_revision().map(|r|r.number).unwrap_or(0)),Mode::Inspect=>format!("{} — revision {}\n\n{}",app.selected_file().unwrap_or(Path::new("file")).display(),app.selected_revision().map(|r|r.number).unwrap_or(0),numbered(&app.inspect)),Mode::SearchResults=>app.search_results.iter().enumerate().map(|(i,h)|format!("{} {}  rev {}  {} matches",if i==app.search_index{"▶"}else{" "},h.path.display(),h.revision,h.matches)).collect::<Vec<_>>().join("\n"),Mode::Activity=>app.activity.iter().enumerate().map(|(i,r)|format!("{} {}  {:<28} {:<6} {}",if i==app.activity_index{"▶"}else{" "},short_time(r.access.epoch),r.access.path.display(),r.access.editor,r.tag.as_deref().unwrap_or(""))).collect::<Vec<_>>().join("\n"),Mode::Main=>String::new()}
}
fn numbered(text: &str) -> String {
    text.lines()
        .enumerate()
        .map(|(i, l)| format!("{:>5}  {l}", i + 1))
        .collect::<Vec<_>>()
        .join("\n")
}
fn short_time(epoch: u64) -> String {
    let seconds = epoch % 86400;
    format!("{:02}:{:02}", seconds / 3600, (seconds % 3600) / 60)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn fixture() -> (PathBuf, Store) {
        static NEXT: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let base = std::env::temp_dir().join(format!(
            "bedit-tui-state-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
        ));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("work")).unwrap();
        let a = base.join("work/a.txt");
        let b = base.join("work/b.txt");
        fs::write(&a, "three\n").unwrap();
        fs::write(&b, "beta\n").unwrap();
        let config = Config::load(base.join("store"), &base.join("missing"), &base).unwrap();
        fs::create_dir_all(&config.root).unwrap();
        let store = Store::new(config);
        mutation::create_revision(&store, &a, "vi", b"one\n", b"two\n").unwrap();
        mutation::create_revision(&store, &a, "vi", b"two\n", b"three\n").unwrap();
        mutation::create_revision(&store, &b, "nano", b"alpha\n", b"beta\n").unwrap();
        (base, store)
    }
    #[test]
    fn selecting_file_updates_history() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        assert_eq!(app.revisions.len(), 2);
        app.move_down(&store).unwrap();
        assert_eq!(app.selected_file().unwrap().file_name().unwrap(), "b.txt");
        assert_eq!(app.revisions.len(), 1);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn repository_tree_collapses_and_expands_without_exposing_store_files() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.tree_index = 0;
        let directory = app.selected_tree().unwrap().path.clone();
        app.toggle_tree(false);
        assert_eq!(app.tree.iter().filter(|node| !node.directory).count(), 0);
        assert!(!app
            .tree
            .iter()
            .any(|node| node.path.starts_with(store.config().root.clone())));
        app.toggle_tree(true);
        assert!(app.tree.iter().any(|node| !node.directory));
        assert!(app.expanded.contains(&directory));
        fs::remove_dir_all(base).unwrap();
    }
    #[test]
    fn revision_navigation_and_diff_marking_are_immediate() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.panel = Panel::History;
        assert!(app.diff.contains("current"));
        app.mark_diff(&store).unwrap();
        app.move_down(&store).unwrap();
        app.mark_diff(&store).unwrap();
        assert!(!app.compare_current);
        assert!(app.diff.contains("rev 2"));
        fs::remove_dir_all(base).unwrap();
    }
    #[test]
    fn search_activity_inspection_and_tag_use_store() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.input = "two".into();
        app.search(&store).unwrap();
        assert!(!app.search_results.is_empty());
        app.jump_search(&store).unwrap();
        assert_eq!(app.mode, Mode::Inspect);
        app.mode = Mode::Main;
        app.input = "checkpoint".into();
        app.tag(&store).unwrap();
        assert!(store
            .revisions()
            .unwrap()
            .iter()
            .any(|r| r.tag.as_deref() == Some("checkpoint")));
        app.mode = Mode::Activity;
        app.jump_activity(&store).unwrap();
        assert_eq!(app.panel, Panel::History);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn restore_confirmation_cancel_and_success_keep_app_usable() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        let path = app.selected_file().unwrap().to_path_buf();
        let before = fs::read(&path).unwrap();
        app.mode = Mode::ConfirmRestore;
        app.mode = Mode::Main;
        assert_eq!(fs::read(&path).unwrap(), before);
        app.restore_rendered = true;
        app.mode = Mode::ConfirmRestore;
        app.restore(&store).unwrap();
        assert_eq!(app.mode, Mode::Main);
        assert!(app.status.contains("Restored revision"));
        assert!(app.revisions.len() >= 3);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn small_terminal_renders_recovery_message_without_panicking() {
        let (base, store) = fixture();
        let app = App::load(&store).unwrap();
        let backend = ratatui::backend::TestBackend::new(40, 8);
        let mut terminal = ratatui::Terminal::new(backend).unwrap();
        terminal.draw(|frame| draw(frame, &app)).unwrap();
        let rendered = terminal
            .backend()
            .buffer()
            .content()
            .iter()
            .map(|cell| cell.symbol())
            .collect::<String>();
        assert!(rendered.contains("Bedit needs"));
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn action_failure_returns_to_main_with_status() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.mode = Mode::ConfirmRestore;
        record_error(&mut app, &io::Error::other("permission denied"));
        assert_eq!(app.mode, Mode::Main);
        assert_eq!(app.status, "Error: permission denied");
        assert!(!app.quit);
        fs::remove_dir_all(base).unwrap();
    }
}
