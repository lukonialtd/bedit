#[cfg(test)]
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
    Filters,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FilterField {
    Path,
    Tag,
    Actor,
    Editor,
    Date,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SearchFilters {
    pub path: String,
    pub tag: String,
    pub actor: String,
    pub editor: String,
    pub date: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchResult {
    pub path: PathBuf,
    pub revision: u64,
    pub matches: usize,
    pub epoch: u64,
    pub editor: String,
    pub actor: String,
    pub tag: Option<String>,
    pub preview: String,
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
    pub filters: SearchFilters,
    pub filter_field: FilterField,
    pub back_mode: Mode,
    pub filter_origin: Mode,
    pub tree_offset: usize,
    pub history_offset: usize,
    pub search_offset: usize,
    pub activity_offset: usize,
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
            filters: SearchFilters::default(),
            filter_field: FilterField::Path,
            back_mode: Mode::Main,
            filter_origin: Mode::Main,
            tree_offset: 0,
            history_offset: 0,
            search_offset: 0,
            activity_offset: 0,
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
        self.activity = all.clone();
        self.activity.sort_by(|a, b| {
            b.access
                .epoch
                .cmp(&a.access.epoch)
                .then(b.number.cmp(&a.number))
        });
        self.rebuild_tree();
        if let Some(path) = self.files.get(self.file_index) {
            self.tree_index = self
                .tree
                .iter()
                .position(|node| !node.directory && node.path == *path)
                .unwrap_or(0);
            keep_visible(self.tree_index, &mut self.tree_offset, 8);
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
        keep_visible(self.revision_index, &mut self.history_offset, 8);
        self.update_diff(store)
    }

    pub fn move_down(&mut self, store: &Store) -> io::Result<()> {
        match self.mode {
            Mode::SearchResults => {
                self.search_index = next(self.search_index, self.search_results.len());
                self.keep_search_visible();
            }
            Mode::Activity => {
                self.activity_index = next(self.activity_index, self.activity.len());
                keep_visible(self.activity_index, &mut self.activity_offset, 8);
            }
            Mode::Inspect => self.inspect_scroll = self.inspect_scroll.saturating_add(1),
            Mode::Main => match self.panel {
                Panel::Files => {
                    self.tree_index = next(self.tree_index, self.tree.len());
                    keep_visible(self.tree_index, &mut self.tree_offset, 8);
                    self.select_tree_file(store)?;
                }
                Panel::History => {
                    self.revision_index = next(self.revision_index, self.revisions.len());
                    keep_visible(self.revision_index, &mut self.history_offset, 8);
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
            Mode::SearchResults => {
                self.search_index = self.search_index.saturating_sub(1);
                self.keep_search_visible();
            }
            Mode::Activity => {
                self.activity_index = self.activity_index.saturating_sub(1);
                keep_visible(self.activity_index, &mut self.activity_offset, 8);
            }
            Mode::Inspect => self.inspect_scroll = self.inspect_scroll.saturating_sub(1),
            Mode::Main => match self.panel {
                Panel::Files => {
                    self.tree_index = self.tree_index.saturating_sub(1);
                    keep_visible(self.tree_index, &mut self.tree_offset, 8);
                    self.select_tree_file(store)?;
                }
                Panel::History => {
                    self.revision_index = self.revision_index.saturating_sub(1);
                    keep_visible(self.revision_index, &mut self.history_offset, 8);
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
            self.back_mode = self.mode.clone();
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
        for r in store.revisions()? {
            if !self.filters.matches(&r) {
                continue;
            }
            let rendered = String::from_utf8_lossy(&store.render(&r)?).into_owned();
            let content_count = rendered.matches(&needle).count();
            let tag_match = r.tag.as_deref().is_some_and(|tag| tag.contains(&needle));
            let count = content_count + usize::from(tag_match);
            if count > 0 {
                let content_preview = rendered
                    .lines()
                    .find(|line| line.contains(&needle))
                    .map(|line| line.replace(&needle, &format!("⟦{needle}⟧")))
                    .unwrap_or_default();
                let preview = if content_preview.is_empty() && tag_match {
                    format!(
                        "tag: {}",
                        r.tag
                            .as_deref()
                            .unwrap_or_default()
                            .replace(&needle, &format!("⟦{needle}⟧"))
                    )
                } else {
                    content_preview
                };
                self.search_results.push(SearchResult {
                    path: r.access.path.clone(),
                    revision: r.number,
                    matches: count,
                    epoch: r.access.epoch,
                    editor: r.access.editor.clone(),
                    actor: r.actor.clone(),
                    tag: r.tag.clone(),
                    preview,
                });
            }
        }
        self.search_results.sort_by(|a, b| {
            a.path
                .cmp(&b.path)
                .then(b.epoch.cmp(&a.epoch))
                .then(b.revision.cmp(&a.revision))
        });
        self.search_index = 0;
        self.search_offset = 0;
        self.mode = Mode::SearchResults;
        Ok(())
    }
    pub fn clear_search(&mut self) {
        self.input.clear();
        self.search_results.clear();
        self.search_index = 0;
        self.search_offset = 0;
    }
    fn keep_search_visible(&mut self) {
        let line = search_result_line(&self.search_results, self.search_index);
        keep_visible(line, &mut self.search_offset, 8);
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
    pub fn filter_activity(&mut self, store: &Store) -> io::Result<()> {
        self.activity = store
            .revisions()?
            .into_iter()
            .filter(|revision| self.filters.matches(revision))
            .collect();
        self.activity.sort_by(|a, b| {
            b.access
                .epoch
                .cmp(&a.access.epoch)
                .then(b.number.cmp(&a.number))
        });
        self.activity_index = 0;
        self.activity_offset = 0;
        self.mode = Mode::Activity;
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
        let today = now_epoch() / 86_400;
        let mut changed_today: BTreeMap<PathBuf, usize> = BTreeMap::new();
        for revision in &self.activity {
            if revision.access.epoch / 86_400 == today {
                *changed_today
                    .entry(revision.access.path.clone())
                    .or_default() += 1;
            }
        }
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
                    let count = changed_today.get(&file).copied().unwrap_or(0);
                    let name = file.file_name().unwrap_or_default().to_string_lossy();
                    self.tree.push(TreeNode {
                        label: if count == 0 {
                            name.into_owned()
                        } else {
                            format!("{name} [{count} today]")
                        },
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
            self.status = match &made.mirror_warning {
                Some(warning) => format!(
                    "Restored revision {} as revision {}; warning: {warning}",
                    r.number, made.number
                ),
                None => format!("Restored revision {} as revision {}", r.number, made.number),
            };
            self.mode = Mode::Main;
            self.refresh(store)?;
            self.revision_index = self
                .revisions
                .iter()
                .position(|revision| revision.number == made.number)
                .unwrap_or(0);
            self.update_diff(store)?;
        }
        Ok(())
    }

    pub fn back(&mut self) {
        self.mode = if self.mode == Mode::Inspect {
            self.back_mode.clone()
        } else {
            Mode::Main
        };
    }

    pub fn page_down(&mut self) {
        match self.mode {
            Mode::Inspect => self.inspect_scroll = self.inspect_scroll.saturating_add(10),
            Mode::SearchResults => {
                self.search_index =
                    (self.search_index + 10).min(self.search_results.len().saturating_sub(1));
                self.keep_search_visible();
            }
            Mode::Activity => {
                self.activity_index =
                    (self.activity_index + 10).min(self.activity.len().saturating_sub(1));
                keep_visible(self.activity_index, &mut self.activity_offset, 8);
            }
            _ => self.diff_scroll = self.diff_scroll.saturating_add(10),
        }
    }

    pub fn page_up(&mut self) {
        match self.mode {
            Mode::Inspect => self.inspect_scroll = self.inspect_scroll.saturating_sub(10),
            Mode::SearchResults => {
                self.search_index = self.search_index.saturating_sub(10);
                self.keep_search_visible();
            }
            Mode::Activity => {
                self.activity_index = self.activity_index.saturating_sub(10);
                keep_visible(self.activity_index, &mut self.activity_offset, 8);
            }
            _ => self.diff_scroll = self.diff_scroll.saturating_sub(10),
        }
    }

    pub fn next_hunk(&mut self) {
        if let Some(line) = hunk_lines(&self.diff)
            .into_iter()
            .find(|line| *line > usize::from(self.diff_scroll))
        {
            self.diff_scroll = line.min(u16::MAX as usize) as u16;
        }
    }

    pub fn previous_hunk(&mut self) {
        if let Some(line) = hunk_lines(&self.diff)
            .into_iter()
            .rev()
            .find(|line| *line < usize::from(self.diff_scroll))
        {
            self.diff_scroll = line.min(u16::MAX as usize) as u16;
        }
    }

    pub fn diff_header(&self) -> String {
        let selected = self.selected_revision().map(|revision| revision.number);
        let left = self.marked_revision.or(selected);
        match (left, selected, self.compare_current) {
            (Some(left), _, true) => format!("rev {left} → current"),
            (Some(left), Some(right), false) => format!("rev {left} → rev {right}"),
            _ => "no comparison".into(),
        }
    }
}

impl SearchFilters {
    fn matches(&self, revision: &Revision) -> bool {
        contains_fold(&revision.access.path.display().to_string(), &self.path)
            && contains_fold(revision.tag.as_deref().unwrap_or(""), &self.tag)
            && contains_fold(&revision.actor, &self.actor)
            && contains_fold(&revision.access.editor, &self.editor)
            && (self.date.is_empty()
                || contains_fold(&revision.access.stamp, &self.date)
                || contains_fold(
                    &format_timestamp(revision.access.epoch, now_epoch()),
                    &self.date,
                ))
    }

    fn field_mut(&mut self, field: FilterField) -> &mut String {
        match field {
            FilterField::Path => &mut self.path,
            FilterField::Tag => &mut self.tag,
            FilterField::Actor => &mut self.actor,
            FilterField::Editor => &mut self.editor,
            FilterField::Date => &mut self.date,
        }
    }
}

impl FilterField {
    fn next(self) -> Self {
        match self {
            Self::Path => Self::Tag,
            Self::Tag => Self::Actor,
            Self::Actor => Self::Editor,
            Self::Editor => Self::Date,
            Self::Date => Self::Path,
        }
    }
}

fn contains_fold(value: &str, needle: &str) -> bool {
    needle.is_empty() || value.to_lowercase().contains(&needle.to_lowercase())
}

fn hunk_lines(diff: &str) -> Vec<usize> {
    diff.lines()
        .enumerate()
        .filter_map(|(index, line)| line.starts_with("@@").then_some(index))
        .collect()
}

fn keep_visible(index: usize, offset: &mut usize, height: usize) {
    if index < *offset {
        *offset = index;
    } else if index >= offset.saturating_add(height) {
        *offset = index + 1 - height;
    }
}

fn search_result_line(results: &[SearchResult], selected: usize) -> usize {
    let mut line = 1;
    let mut previous: Option<&Path> = None;
    for (index, result) in results.iter().enumerate() {
        if previous != Some(result.path.as_path()) {
            line += 2;
            previous = Some(&result.path);
        }
        if index == selected {
            return line;
        }
        line += 1 + usize::from(!result.preview.is_empty());
    }
    line
}

fn next(index: usize, len: usize) -> usize {
    if len == 0 {
        0
    } else {
        (index + 1).min(len - 1)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum LayoutClass {
    Wide,
    Medium,
    Minimum,
    TooSmall,
}

fn layout_class(width: u16, height: u16) -> LayoutClass {
    if width < 38 || height < 10 {
        LayoutClass::TooSmall
    } else if width < 50 || height < 14 {
        LayoutClass::Minimum
    } else if width < 80 {
        LayoutClass::Medium
    } else {
        LayoutClass::Wide
    }
}

fn diff_panel_height(class: LayoutClass, terminal_height: u16) -> u16 {
    if class == LayoutClass::Minimum || terminal_height < 15 {
        3
    } else if terminal_height >= 18 {
        9
    } else {
        6
    }
}

fn style_diff_line(line: &str) -> ratatui::style::Style {
    use ratatui::style::{Color, Style};
    let foreground = if line.starts_with("@@") {
        Color::Cyan
    } else if line.starts_with("---") || line.starts_with("+++") {
        Color::Yellow
    } else if line.starts_with('+') {
        Color::Green
    } else if line.starts_with('-') {
        Color::Red
    } else {
        Color::White
    };
    Style::default().fg(foreground).bg(Color::Black)
}

fn now_epoch() -> u64 {
    use std::time::{SystemTime, UNIX_EPOCH};
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

fn utc_parts(epoch: u64) -> (i32, u32, u32, u32, u32, u32, i64) {
    let raw = epoch.min(i64::MAX as u64) as libc::time_t;
    let mut output = std::mem::MaybeUninit::<libc::tm>::uninit();
    let result = unsafe { libc::gmtime_r(&raw, output.as_mut_ptr()) };
    if result.is_null() {
        return (1970, 1, 1, 0, 0, 0, 0);
    }
    let parts = unsafe { output.assume_init() };
    (
        parts.tm_year + 1900,
        (parts.tm_mon + 1) as u32,
        parts.tm_mday as u32,
        parts.tm_hour as u32,
        parts.tm_min as u32,
        parts.tm_sec as u32,
        epoch as i64 / 86_400,
    )
}

fn format_timestamp(epoch: u64, now: u64) -> String {
    if epoch == 0 {
        return "unknown".into();
    }
    let (year, month, day, hour, minute, second, epoch_day) = utc_parts(epoch);
    let (now_year, _, _, _, _, _, now_day) = utc_parts(now);
    if epoch_day == now_day {
        format!("{hour:02}:{minute:02}:{second:02}")
    } else if epoch_day + 1 == now_day {
        format!("Yesterday {hour:02}:{minute:02}")
    } else if year == now_year {
        const MONTHS: [&str; 12] = [
            "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
        ];
        format!(
            "{} {day:02} {hour:02}:{minute:02}",
            MONTHS[(month.saturating_sub(1) as usize).min(11)]
        )
    } else {
        format!("{year:04}-{month:02}-{day:02} {hour:02}:{minute:02}")
    }
}

fn fit(value: String, width: usize) -> String {
    let count = value.chars().count();
    if count <= width {
        return value;
    }
    if width <= 1 {
        return "…".chars().take(width).collect();
    }
    let mut result: String = value.chars().take(width - 1).collect();
    result.push('…');
    result
}

fn timeline_row(revision: &Revision, current: bool, width: usize) -> String {
    let marker = if current { "● CURRENT" } else { "●" };
    let time = format_timestamp(revision.access.epoch, now_epoch());
    let tag = revision
        .tag
        .as_deref()
        .map(|tag| format!(" ★ {tag}"))
        .unwrap_or_default();
    let row = if width >= 64 {
        format!(
            "{marker} rev {:<4} {:<16} {:<7} {:<10}{tag}",
            revision.number, time, revision.access.editor, revision.actor
        )
    } else if width >= 42 {
        format!(
            "{marker} r{} {} {} {}{tag}",
            revision.number, time, revision.access.editor, revision.actor
        )
    } else {
        format!("{marker} r{} {}{tag}", revision.number, time)
    };
    fit(row, width)
}

fn activity_row(revision: &Revision, width: usize) -> String {
    let tag = revision
        .tag
        .as_deref()
        .map(|tag| format!(" ★ {tag}"))
        .unwrap_or_default();
    let path = revision.access.path.display();
    let row = if width >= 80 {
        let path = fit(path.to_string(), 30);
        format!(
            "{:<16} {:<30} {:<7} {:<10}{tag}",
            format_timestamp(revision.access.epoch, now_epoch()),
            path,
            revision.access.editor,
            revision.actor
        )
    } else {
        format!(
            "{} {} {} {}{tag}",
            format_timestamp(revision.access.epoch, now_epoch()),
            path,
            revision.access.editor,
            revision.actor
        )
    };
    fit(row, width)
}
fn unified_diff(
    left: &[u8],
    right: &[u8],
    left_label: &str,
    right_label: String,
) -> io::Result<String> {
    use std::process::Command;
    use std::sync::atomic::{AtomicUsize, Ordering};
    static NEXT_DIFF: AtomicUsize = AtomicUsize::new(0);
    let dir = std::env::temp_dir().join(format!(
        "bedit-tui-diff-{}-{}",
        std::process::id(),
        NEXT_DIFF.fetch_add(1, Ordering::Relaxed)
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
    let store = Store::from_environment()?;
    let config = store.config();
    for path in [
        &config.access,
        &config.backups,
        &config.edits,
        &config.dirs,
        &config.tags,
    ] {
        config.create_dir_all(path)?;
    }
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
    if app.mode == Mode::Filters {
        match key {
            Esc => app.mode = app.filter_origin.clone(),
            Enter => {
                if matches!(app.filter_origin, Mode::SearchInput | Mode::SearchResults) {
                    app.search(store)?;
                } else if app.filter_origin == Mode::Activity {
                    app.filter_activity(store)?;
                } else {
                    app.mode = Mode::Main;
                    app.status = "Filters saved; use / or H to apply".into();
                }
            }
            Tab | Down => app.filter_field = app.filter_field.next(),
            Backspace => {
                app.filters.field_mut(app.filter_field).pop();
            }
            Char(c) => app.filters.field_mut(app.filter_field).push(c),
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
                app.back()
            }
        }
        Esc => app.back(),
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
        Char('f') => {
            app.filter_origin = app.mode.clone();
            app.mode = Mode::Filters;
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
        Char('n') => app.next_hunk(),
        Char('N') => app.previous_hunk(),
        PageDown => app.page_down(),
        PageUp => app.page_up(),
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
    let class = layout_class(area.width, area.height);
    if class == LayoutClass::TooSmall {
        frame.render_widget(
            Paragraph::new("Terminal too small\nResize to 38×10 or press q")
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
            Constraint::Min(5),
            Constraint::Length(diff_panel_height(class, area.height)),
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
    let mut fs_state = ListState::default()
        .with_offset(app.tree_offset)
        .with_selected((!files.is_empty()).then_some(app.tree_index));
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
    let history_width = top[1].width.saturating_sub(2) as usize;
    let history: Vec<_> = app
        .revisions
        .iter()
        .enumerate()
        .map(|(i, r)| {
            let mut item = ListItem::new(timeline_row(r, i == 0, history_width));
            if r.tag.is_some() {
                item = item.style(
                    Style::default()
                        .fg(Color::Magenta)
                        .add_modifier(Modifier::BOLD),
                );
            } else if i == 0 {
                item = item.style(Style::default().fg(Color::Green));
            }
            item
        })
        .collect();
    let mut hs = ListState::default()
        .with_offset(app.history_offset)
        .with_selected((!history.is_empty()).then_some(app.revision_index));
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
        .map(|line| Line::from(Span::styled(line.to_owned(), style_diff_line(line))))
        .collect();
    let marked = app
        .marked_revision
        .map(|revision| format!(" · MARKED rev {revision}"))
        .unwrap_or_default();
    let label = format!(" DIFF — {}{} ", app.diff_header(), marked);
    frame.render_widget(
        Paragraph::new(diff_lines)
            .style(Style::default().fg(Color::White).bg(Color::Black))
            .scroll((app.diff_scroll, 0))
            .block(
                Block::default()
                    .title(label)
                    .borders(Borders::ALL)
                    .style(Style::default().fg(Color::White).bg(Color::Black))
                    .border_style(active(app, Panel::Diff).bg(Color::Black)),
            ),
        outer[2],
    );
    let keys = if class == LayoutClass::Wide {
        "↑↓ navigate  ←→ panels  PgUp/PgDn scroll  n/N hunks  Enter inspect  d diff  c current  t tag  g goto  r restore  e editor  / search  f filters  H activity  ? help  q quit"
    } else {
        "↑↓ nav  ←→ panel  Enter open  / search  f filter  ? help  q quit"
    };
    frame.render_widget(Paragraph::new(format!("{} | {keys}", app.status)), outer[3]);
    if app.mode != Mode::Main {
        let popup = ratatui::layout::Rect {
            x: area.x + 5,
            y: area.y + 3,
            width: area.width - 10,
            height: area.height - 6,
        };
        frame.render_widget(Clear, popup);
        let text = overlay_text_with_width(app, popup.width.saturating_sub(2) as usize);
        frame.render_widget(
            Paragraph::new(text)
                .style(if app.mode == Mode::Inspect {
                    Style::default().fg(Color::White).bg(Color::Black)
                } else {
                    Style::default().bg(Color::Black)
                })
                .scroll((
                    match app.mode {
                        Mode::Inspect => app.inspect_scroll,
                        Mode::SearchResults => app.search_offset.min(u16::MAX as usize) as u16,
                        Mode::Activity => app.activity_offset.min(u16::MAX as usize) as u16,
                        _ => 0,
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
#[cfg(test)]
fn overlay_text(app: &App) -> String {
    overlay_text_with_width(app, 110)
}

fn overlay_text_with_width(app: &App, width: usize) -> String {
    match app.mode {
        Mode::Help => "↑/↓ or j/k navigate\n←/→ or h/l panels\nPgUp/PgDn scroll   n/N diff hunks\nEnter inspect/select\nd mark/compare revisions   c marked → current\nt tag   g goto rendered state   r restore backup\ne open protected editor   / historical search   f metadata filters\nH global activity   Esc back   q quit".into(),
        Mode::SearchInput => format!(
            "Search all rendered revisions: {}_\n\nEnter search   Esc cancel (use f before/after search for filters)",
            app.input
        ),
        Mode::TagInput => format!("Tag selected revision: {}_", app.input),
        Mode::ConfirmRestore => {
            let action = if app.restore_rendered { "Goto" } else { "Restore" };
            let detail = if app.restore_rendered {
                "The historical state becomes a NEW revision."
            } else {
                "The historical backup becomes a NEW revision."
            };
            format!(
                "{action} {} revision {}?\n\nCurrent state will be preserved automatically before this revision becomes current.\n{detail}\n\nEnter/y confirm   Esc/n cancel",
                app.selected_file().unwrap_or(Path::new("file")).display(),
                app.selected_revision().map(|r| r.number).unwrap_or(0)
            )
        }
        Mode::Inspect => {
            let metadata = app.selected_revision().map(|revision| {
                format!(
                    "{} — revision {}\nTime: {}\nEditor: {}\nActor: {}\nTag: {}",
                    revision.access.path.display(),
                    revision.number,
                    format_timestamp(revision.access.epoch, now_epoch()),
                    revision.access.editor,
                    revision.actor,
                    revision.tag.as_deref().unwrap_or("—")
                )
            }).unwrap_or_else(|| "No revision selected".into());
            format!("{metadata}\n\n{}", numbered(&app.inspect))
        }
        Mode::SearchResults => search_results_text(app, width),
        Mode::Activity => activity_text(app, width),
        Mode::Filters => format!(
            "METADATA FILTERS — {:?}\n\n{} path: {}_\n{} tag: {}_\n{} actor/user: {}_\n{} editor: {}_\n{} date/time: {}_\n\nTab/↓ next field   Enter apply   Esc back",
            app.filter_field,
            selected_filter(app, FilterField::Path), app.filters.path,
            selected_filter(app, FilterField::Tag), app.filters.tag,
            selected_filter(app, FilterField::Actor), app.filters.actor,
            selected_filter(app, FilterField::Editor), app.filters.editor,
            selected_filter(app, FilterField::Date), app.filters.date,
        ),
        Mode::Main => String::new(),
    }
}

fn selected_filter(app: &App, field: FilterField) -> &'static str {
    if app.filter_field == field {
        "▶"
    } else {
        " "
    }
}

fn search_results_text(app: &App, width: usize) -> String {
    let mut lines = vec![format!(
        "SEARCH: {}  ({} result{})",
        app.input,
        app.search_results.len(),
        if app.search_results.len() == 1 {
            ""
        } else {
            "s"
        }
    )];
    let mut previous: Option<&Path> = None;
    for (index, hit) in app.search_results.iter().enumerate() {
        if previous != Some(hit.path.as_path()) {
            lines.push(String::new());
            lines.push(fit(hit.path.display().to_string(), width));
            previous = Some(&hit.path);
        }
        let tag = hit
            .tag
            .as_deref()
            .map(|tag| format!(" ★ {tag}"))
            .unwrap_or_default();
        lines.push(fit(
            format!(
                "{} rev {}  {}  {}  {}  {} match{}{}",
                if index == app.search_index {
                    "▶"
                } else {
                    " "
                },
                hit.revision,
                format_timestamp(hit.epoch, now_epoch()),
                hit.editor,
                hit.actor,
                hit.matches,
                if hit.matches == 1 { "" } else { "es" },
                tag
            ),
            width,
        ));
        if !hit.preview.is_empty() {
            lines.push(fit(format!("    {}", hit.preview), width));
        }
    }
    lines.join("\n")
}

fn activity_text(app: &App, width: usize) -> String {
    let files = app
        .activity
        .iter()
        .map(|revision| &revision.access.path)
        .collect::<BTreeSet<_>>()
        .len();
    let editors = app
        .activity
        .iter()
        .map(|revision| revision.access.editor.as_str())
        .collect::<BTreeSet<_>>()
        .len();
    let mut lines = vec![format!(
        "RECENT ACTIVITY — {} revisions · {} files · {} editors",
        app.activity.len(),
        files,
        editors
    )];
    lines.extend(app.activity.iter().enumerate().map(|(index, revision)| {
        format!(
            "{} {}",
            if index == app.activity_index {
                "▶"
            } else {
                " "
            },
            activity_row(revision, width.saturating_sub(2))
        )
    }));
    lines.join("\n")
}
fn numbered(text: &str) -> String {
    text.lines()
        .enumerate()
        .map(|(i, l)| format!("{:>5}  {l}", i + 1))
        .collect::<Vec<_>>()
        .join("\n")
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
        assert!(rendered.contains("Terminal too small"));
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

    #[test]
    fn search_groups_rendered_content_and_applies_metadata_filters() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.input = "three".into();
        app.filters.editor = "vi".into();
        app.filters.path = "a.txt".into();
        app.search(&store).unwrap();
        assert_eq!(app.search_results.len(), 1);
        let hit = &app.search_results[0];
        assert_eq!(hit.matches, 1);
        assert_eq!(hit.editor, "vi");
        assert!(!hit.actor.is_empty());
        assert!(overlay_text(&app).contains("1 match"));
        assert!(overlay_text(&app).contains("⟦three⟧"));
        app.filters.editor = "nano".into();
        app.search(&store).unwrap();
        assert!(app.search_results.is_empty());
        app.filters.editor.clear();
        app.filters.path.clear();
        app.filters.tag.clear();
        app.filters.date = store.revisions().unwrap()[0]
            .access
            .stamp
            .chars()
            .take(10)
            .collect();
        app.search(&store).unwrap();
        assert!(!app.search_results.is_empty());
        app.clear_search();
        assert!(app.search_results.is_empty());
        assert!(app.input.is_empty());
        assert_eq!(app.search_index, 0);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn search_navigation_jump_and_back_preserve_results_and_viewport() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.input = "t".into();
        app.search(&store).unwrap();
        assert!(app.search_results.len() >= 2);
        app.move_down(&store).unwrap();
        let selected = app.search_results[app.search_index].clone();
        let index = app.search_index;
        app.jump_search(&store).unwrap();
        assert_eq!(app.mode, Mode::Inspect);
        assert_eq!(app.selected_revision().unwrap().number, selected.revision);
        app.back();
        assert_eq!(app.mode, Mode::SearchResults);
        assert_eq!(app.search_index, index);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn timestamps_and_metadata_rows_adapt_to_width() {
        let (base, store) = fixture();
        let revision = store.revisions().unwrap().remove(0);
        let recent = format_timestamp(revision.access.epoch, revision.access.epoch + 1);
        assert_eq!(recent.len(), 8);
        let yesterday = format_timestamp(revision.access.epoch, revision.access.epoch + 86_400);
        assert!(yesterday.starts_with("Yesterday "));
        let wide = timeline_row(&revision, true, 100);
        assert!(wide.contains(&revision.access.editor));
        assert!(wide.contains(&revision.actor));
        let narrow = timeline_row(&revision, true, 32);
        assert!(narrow.len() <= 32);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn tags_are_prominent_searchable_and_refresh_immediately() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.input = "parser working".into();
        app.tag(&store).unwrap();
        assert!(
            timeline_row(app.selected_revision().unwrap(), true, 100).contains("★ parser working")
        );
        app.input = "parser working".into();
        app.search(&store).unwrap();
        assert_eq!(app.search_results.len(), 1);
        assert!(app.search_results[0].preview.contains("⟦parser working⟧"));
        app.input = "three".into();
        app.filters.tag = "parser".into();
        app.search(&store).unwrap();
        assert_eq!(app.search_results.len(), 1);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn activity_is_newest_first_includes_metadata_and_jumps() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        assert!(app
            .activity
            .windows(2)
            .all(|pair| pair[0].access.epoch >= pair[1].access.epoch));
        let row = activity_row(&app.activity[0], 200);
        assert!(row.contains(&app.activity[0].access.editor));
        assert!(row.contains(&app.activity[0].actor));
        app.jump_activity(&store).unwrap();
        assert_eq!(
            app.selected_revision().unwrap().number,
            app.activity[0].number
        );
        let actor = app.activity[0].actor.clone();
        app.filters.actor = actor;
        app.filter_activity(&store).unwrap();
        assert!(app
            .activity
            .iter()
            .all(|revision| app.filters.matches(revision)));
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn stored_sudo_actor_is_used_by_timeline_activity_search_and_inspection() {
        let base = std::env::temp_dir()
            .join("long-path-that-must-not-push-stored-actor-out-of-the-activity-row")
            .join(format!("bedit-tui-sudo-actor-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("work")).unwrap();
        let path = base.join("work/a.txt");
        fs::write(&path, "after\n").unwrap();
        let mut config = Config::load(base.join("store"), &base.join("missing"), &base).unwrap();
        config.history_owner = "root".into();
        config.actor = "faf".into();
        let store = Store::new(config);
        mutation::create_revision(&store, &path, "vi", b"before\n", b"after\n").unwrap();

        let mut app = App::load(&store).unwrap();
        let revision = app.selected_revision().unwrap();
        assert_eq!(revision.actor, "faf");
        assert!(timeline_row(revision, true, 100).contains("faf"));
        assert!(activity_row(&app.activity[0], 100).contains("faf"));
        app.input = "after".into();
        app.search(&store).unwrap();
        assert_eq!(app.search_results[0].actor, "faf");
        app.mode = Mode::Inspect;
        assert!(overlay_text(&app).contains("faf"));
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn diff_hunks_pages_and_comparisons_preserve_state() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.diff = "@@ -1 +1 @@\n-a\n+b\nctx\n@@ -20 +20 @@\n-c\n+d\n".into();
        app.next_hunk();
        assert_eq!(app.diff_scroll, 4);
        app.previous_hunk();
        assert_eq!(app.diff_scroll, 0);
        app.page_down();
        assert!(app.diff_scroll > 0);
        app.mark_diff(&store).unwrap();
        let marked = app.marked_revision;
        app.move_down(&store).unwrap();
        app.mark_diff(&store).unwrap();
        assert_eq!(app.marked_revision, marked);
        assert!(!app.compare_current);
        assert!(app.diff_header().contains('→'));
        app.compare_to_current(&store).unwrap();
        assert!(app.diff_header().ends_with("current"));
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn diff_lines_use_semantic_foregrounds_on_black() {
        use ratatui::style::{Color, Style};
        assert_eq!(
            style_diff_line(" context"),
            Style::default().fg(Color::White).bg(Color::Black)
        );
        assert_eq!(
            style_diff_line("+added"),
            Style::default().fg(Color::Green).bg(Color::Black)
        );
        assert_eq!(
            style_diff_line("-removed"),
            Style::default().fg(Color::Red).bg(Color::Black)
        );
        assert_eq!(
            style_diff_line("@@ -1 +1 @@"),
            Style::default().fg(Color::Cyan).bg(Color::Black)
        );
        assert_eq!(
            style_diff_line("--- before"),
            Style::default().fg(Color::Yellow).bg(Color::Black)
        );
        assert_eq!(
            style_diff_line("+++ after"),
            Style::default().fg(Color::Yellow).bg(Color::Black)
        );
        assert_eq!(
            style_diff_line("not + an addition"),
            Style::default().fg(Color::White).bg(Color::Black)
        );
    }

    #[test]
    fn normal_diff_panel_is_three_rows_taller_without_squeezing_small_layouts() {
        assert_eq!(diff_panel_height(LayoutClass::Wide, 30), 9);
        assert_eq!(diff_panel_height(LayoutClass::Medium, 18), 9);
        assert_eq!(diff_panel_height(LayoutClass::Medium, 14), 3);
        assert_eq!(diff_panel_height(LayoutClass::Minimum, 12), 3);
    }

    #[test]
    fn inspect_popup_file_body_renders_white() {
        use ratatui::style::Color;
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.mode = Mode::Inspect;
        app.inspect = "popup-white-body".into();
        let backend = ratatui::backend::TestBackend::new(100, 30);
        let mut terminal = ratatui::Terminal::new(backend).unwrap();
        terminal.draw(|frame| draw(frame, &app)).unwrap();
        let cells = terminal.backend().buffer().content();
        let expected: Vec<_> = "popup-white-body"
            .chars()
            .map(|value| value.to_string())
            .collect();
        let start = cells
            .windows(expected.len())
            .position(|window| {
                window
                    .iter()
                    .zip(&expected)
                    .all(|(cell, expected)| cell.symbol() == expected)
            })
            .unwrap();
        assert!(cells[start..start + "popup-white-body".len()]
            .iter()
            .all(|cell| cell.fg == Color::White));
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn files_and_history_active_styles_remain_unchanged() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.panel = Panel::Files;
        assert_eq!(
            active(&app, Panel::Files),
            ratatui::style::Style::default().fg(ratatui::style::Color::Cyan)
        );
        app.panel = Panel::History;
        assert_eq!(
            active(&app, Panel::History),
            ratatui::style::Style::default().fg(ratatui::style::Color::Cyan)
        );
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn inspection_has_metadata_and_returns_to_preserved_viewport() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.revision_index = 1;
        app.diff_scroll = 7;
        app.inspect_selected(&store).unwrap();
        assert_eq!(app.inspect_scroll, 0);
        let text = overlay_text(&app);
        assert!(text.contains("Editor:"));
        assert!(text.contains("Actor:"));
        app.inspect_scroll = 9;
        app.back();
        assert_eq!(app.mode, Mode::Main);
        assert_eq!(app.revision_index, 1);
        assert_eq!(app.diff_scroll, 7);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn restore_and_goto_explain_safety_and_select_new_revision() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        app.restore_rendered = true;
        app.mode = Mode::ConfirmRestore;
        let prompt = overlay_text(&app);
        assert!(prompt.contains("NEW revision"));
        assert!(prompt.contains("preserved automatically"));
        let before = app.revisions.len();
        app.restore(&store).unwrap();
        assert_eq!(app.revisions.len(), before + 1);
        assert_eq!(app.revision_index, 0);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn tree_recent_counts_and_viewports_persist() {
        let (base, store) = fixture();
        let mut app = App::load(&store).unwrap();
        assert!(app
            .tree
            .iter()
            .any(|node| !node.directory && node.label.contains("today")));
        app.tree_offset = 3;
        app.panel = Panel::History;
        app.panel = Panel::Files;
        assert_eq!(app.tree_offset, 3);
        let expanded = app.expanded.clone();
        app.mode = Mode::Help;
        app.back();
        assert_eq!(app.expanded, expanded);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn responsive_layout_has_wide_medium_minimum_and_recovery_classes() {
        assert_eq!(layout_class(100, 30), LayoutClass::Wide);
        assert_eq!(layout_class(60, 18), LayoutClass::Medium);
        assert_eq!(layout_class(42, 12), LayoutClass::Minimum);
        assert_eq!(layout_class(30, 7), LayoutClass::TooSmall);
        let (base, store) = fixture();
        let app = App::load(&store).unwrap();
        for (width, height) in [(100, 30), (60, 18), (42, 12), (30, 7)] {
            let backend = ratatui::backend::TestBackend::new(width, height);
            let mut terminal = ratatui::Terminal::new(backend).unwrap();
            terminal.draw(|frame| draw(frame, &app)).unwrap();
        }
        fs::remove_dir_all(base).unwrap();
    }
}
