mod picker;

use std::collections::HashMap;
use std::os::fd::{AsRawFd, OwnedFd};
use std::panic::{self, AssertUnwindSafe};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread;
use std::time::Duration;

use crossbeam_channel::{Receiver, SendTimeoutError, Sender, TrySendError};
use mlua::prelude::*;
use rustix::event::{EventfdFlags, eventfd};
use rustix::io::{read, write};
use weld_core::complete;
use weld_core::{
    DirEntryItem, FileEdits, GitStatusMap, GrepResult, LintRequest, LintResult,
    ReplaceApplyResult, ReplaceOptions, ReplacePreviewResult, TreeFindOptions, VERSION,
    apply_edits, apply_replace, copy_path, fuzzy_rank, git_branch, git_status_tree, grep_files,
    list_dir, load_theme, preview_replace, read_optional, remove_path, run_lint, scan_todos,
    tree_find, write_atomic,
};

const JOB_QUEUE_CAP: usize = 64;
const EVENT_QUEUE_CAP: usize = 256;
const WORKER_THREADS: usize = 4;

enum JobKind {
    Grep {
        root: PathBuf,
        pattern: String,
        max_results: usize,
    },
    ReplacePreview(ReplaceOptions),
    ReplaceApply(ReplaceOptions),
    ReplaceEdits {
        root: PathBuf,
        files: Vec<FileEdits>,
    },
    GitStatusTree {
        root: PathBuf,
        untracked_all: bool,
    },
    ScanDirs(Vec<PathBuf>),
    TreeFind(TreeFindOptions),
    CopyPath {
        src: PathBuf,
        dst: PathBuf,
    },
    RemovePath(PathBuf),
    Lint(LintRequest),
    Picker(picker::Task),
}

struct Job {
    id: u64,
    cancel: Arc<AtomicBool>,
    kind: JobKind,
}

enum EventPayload {
    Grep(GrepResult),
    ReplacePreview(ReplacePreviewResult),
    ReplaceApply(ReplaceApplyResult),
    GitStatusTree(Option<GitStatusMap>),
    ScanDirs(Vec<(PathBuf, Result<Vec<DirEntryItem>, String>)>),
    TreeFind(Vec<(Vec<u8>, bool, u32)>),
    Done,
    Lint(LintResult),
    /// Picker progress (`done = false`) or completion.
    Picker {
        done: bool,
    },
    Error(String),
}

struct JobEvent {
    id: u64,
    payload: EventPayload,
}

struct Runtime {
    event_fd: Arc<OwnedFd>,
    job_tx: Mutex<Option<Sender<Job>>>,
    event_rx: Receiver<JobEvent>,
    next_id: AtomicU64,
    active: Arc<Mutex<HashMap<u64, Arc<AtomicBool>>>>,
    shutting_down: Arc<AtomicBool>,
}

static RUNTIME: OnceLock<Result<Runtime, String>> = OnceLock::new();

#[derive(Default)]
struct CompletionState {
    lists: HashMap<String, Vec<complete::CompletionEntry>>,
    frecency: Option<complete::Frecency>,
}

static COMPLETION: Mutex<Option<CompletionState>> = Mutex::new(None);

fn with_completion<R>(f: impl FnOnce(&mut CompletionState) -> R) -> R {
    // A panic while ranking leaves only cached lists behind, so a poisoned lock is still usable.
    let mut state = COMPLETION.lock().unwrap_or_else(|e| e.into_inner());
    f(state.get_or_insert_default())
}

/// Item fields as Lua strings. Pushing a `&str` key is a protected call, which dominates with
/// thousands of items.
struct ItemKeys([LuaString; 9]);

impl ItemKeys {
    fn new(lua: &Lua) -> LuaResult<Self> {
        let key = |name| lua.create_string(name);
        Ok(Self([
            key("label")?,
            key("filterText")?,
            key("sortText")?,
            key("insertText")?,
            key("textEdit")?,
            key("newText")?,
            key("kind")?,
            key("score_offset")?,
            key("source")?,
        ]))
    }

    fn entry(&self, item: &LuaTable) -> complete::CompletionEntry {
        let [
            label,
            filter,
            sort,
            insert,
            edit,
            new_text,
            kind,
            offset,
            source,
        ] = &self.0;
        // Servers send `null` and the odd invalid UTF-8.
        let text = |table: &LuaTable, key: &LuaString| match table.raw_get::<Option<String>>(key) {
            Ok(value) => value,
            Err(_) => table
                .raw_get::<LuaString>(key)
                .ok()
                .map(|s| s.to_string_lossy()),
        };
        let number = |key: &LuaString| item.raw_get::<Option<i32>>(key).ok().flatten().unwrap_or(0);
        let edit = item.raw_get::<Option<LuaTable>>(edit).ok().flatten();
        complete::CompletionEntry {
            label: text(item, label).unwrap_or_default(),
            filter_text: text(item, filter),
            sort_text: text(item, sort),
            insert_text: edit
                .and_then(|edit| text(&edit, new_text))
                .or_else(|| text(item, insert)),
            kind: number(kind) as u32,
            score_offset: number(offset),
            source: text(item, source).unwrap_or_default(),
        }
    }
}

fn signal_eventfd(fd: &OwnedFd) {
    let val = 1u64.to_ne_bytes();
    let _ = write(fd, &val);
}

fn clear_eventfd(fd: &OwnedFd) {
    let mut buf = [0u8; 8];
    while read(fd, &mut buf).is_ok() {}
}

fn get_runtime() -> LuaResult<&'static Runtime> {
    let res = RUNTIME.get_or_init(|| {
        let efd = eventfd(0, EventfdFlags::NONBLOCK | EventfdFlags::CLOEXEC)
            .map_err(|e| format!("failed to create eventfd: {e}"))?;
        let efd = Arc::new(efd);

        let (job_tx, job_rx) = crossbeam_channel::bounded::<Job>(JOB_QUEUE_CAP);
        let (event_tx, event_rx) = crossbeam_channel::bounded::<JobEvent>(EVENT_QUEUE_CAP);
        let active: Arc<Mutex<HashMap<u64, Arc<AtomicBool>>>> =
            Arc::new(Mutex::new(HashMap::new()));
        let shutting_down = Arc::new(AtomicBool::new(false));

        for idx in 0..WORKER_THREADS {
            let rx = job_rx.clone();
            let tx = event_tx.clone();
            let efd_clone = Arc::clone(&efd);
            let active_clone = Arc::clone(&active);
            let shutdown_clone = Arc::clone(&shutting_down);
            thread::Builder::new()
                .name(format!("weld-worker-{idx}"))
                .spawn(move || {
                    while let Ok(job) = rx.recv() {
                        let job_id = job.id;
                        let cancel = Arc::clone(&job.cancel);
                        let outcome = panic::catch_unwind(AssertUnwindSafe(|| match job.kind {
                            JobKind::Grep {
                                root,
                                pattern,
                                max_results,
                            } => match grep_files(&root, &pattern, max_results, &cancel) {
                                Ok(r) => EventPayload::Grep(r),
                                Err(e) => EventPayload::Error(e),
                            },
                            JobKind::ReplacePreview(opts) => match preview_replace(&opts, &cancel) {
                                Ok(r) => EventPayload::ReplacePreview(r),
                                Err(e) => EventPayload::Error(e),
                            },
                            JobKind::ReplaceApply(opts) => match apply_replace(&opts, &cancel) {
                                Ok(r) => EventPayload::ReplaceApply(r),
                                Err(e) => EventPayload::Error(e),
                            },
                            JobKind::ReplaceEdits { root, files } => {
                                EventPayload::ReplaceApply(apply_edits(&root, &files, &cancel))
                            }
                            JobKind::GitStatusTree {
                                root,
                                untracked_all,
                            } => EventPayload::GitStatusTree(git_status_tree(&root, untracked_all)),
                            JobKind::ScanDirs(dirs) => EventPayload::ScanDirs(
                                dirs.into_iter()
                                    .map(|dir| {
                                        let entries = list_dir(&dir);
                                        (dir, entries)
                                    })
                                    .collect(),
                            ),
                            JobKind::TreeFind(opts) => match tree_find(&opts, &cancel) {
                                Ok(r) => EventPayload::TreeFind(r),
                                Err(e) => EventPayload::Error(e),
                            },
                            JobKind::CopyPath { src, dst } => match copy_path(&src, &dst) {
                                Ok(()) => EventPayload::Done,
                                Err(e) => EventPayload::Error(e),
                            },
                            JobKind::RemovePath(path) => match remove_path(&path) {
                                Ok(()) => EventPayload::Done,
                                Err(e) => EventPayload::Error(e),
                            },
                            JobKind::Lint(req) => match run_lint(&req, &cancel) {
                                Ok(r) => EventPayload::Lint(r),
                                Err(e) => EventPayload::Error(e),
                            },
                            JobKind::Picker(task) => {
                                // Progress may be dropped when the queue is full: `done` never is.
                                let progress = || {
                                    let payload = EventPayload::Picker { done: false };
                                    if tx.try_send(JobEvent { id: job_id, payload }).is_ok() {
                                        signal_eventfd(&efd_clone);
                                    }
                                };
                                match task.run(&cancel, &progress) {
                                    Ok(()) => EventPayload::Picker { done: true },
                                    Err(e) => EventPayload::Error(e),
                                }
                            }
                        }));

                        if let Ok(mut map) = active_clone.lock() {
                            map.remove(&job_id);
                        }

                        let payload = match outcome {
                            Ok(p) => p,
                            Err(_) => EventPayload::Error("worker panicked".to_string()),
                        };

                        // Backpressure delivery: never silently drop accepted job events when queue is full.
                        let mut pending = JobEvent {
                            id: job_id,
                            payload,
                        };
                        while !shutdown_clone.load(Ordering::Acquire) {
                            match tx.send_timeout(pending, Duration::from_millis(25)) {
                                Ok(()) => {
                                    signal_eventfd(&efd_clone);
                                    break;
                                }
                                Err(SendTimeoutError::Timeout(ev)) => {
                                    pending = ev;
                                    // Re-signal eventfd so main loop drains pending items.
                                    signal_eventfd(&efd_clone);
                                }
                                Err(SendTimeoutError::Disconnected(_)) => break,
                            }
                        }
                    }
                })
                .map_err(|e| format!("failed to spawn worker thread: {e}"))?;
        }

        Ok(Runtime {
            event_fd: efd,
            job_tx: Mutex::new(Some(job_tx)),
            event_rx,
            next_id: AtomicU64::new(1),
            active,
            shutting_down,
        })
    });

    res.as_ref().map_err(|e| LuaError::runtime(e.clone()))
}

fn replace_options(opts: &LuaTable) -> LuaResult<ReplaceOptions> {
    let text: Option<LuaString> = opts.get("text")?;
    Ok(ReplaceOptions {
        root: opts.get("root")?,
        pattern: opts.get("pattern")?,
        replacement: opts.get("replacement")?,
        globs: opts.get::<Option<_>>("globs")?.unwrap_or_default(),
        flags: opts.get::<Option<_>>("flags")?.unwrap_or_default(),
        paths: opts.get::<Option<_>>("paths")?.unwrap_or_default(),
        text: text.map(|text| text.as_bytes().to_vec()),
        max_matches: opts.get::<Option<_>>("max_matches")?.unwrap_or(0),
        stamps: opts.get::<Option<_>>("stamps")?.unwrap_or_default(),
    })
}

fn guard_lua<F, T>(f: F) -> LuaResult<T>
where
    F: FnOnce() -> LuaResult<T>,
{
    match panic::catch_unwind(AssertUnwindSafe(f)) {
        Ok(res) => res,
        Err(_) => Err(LuaError::runtime("weld native call panicked")),
    }
}

fn submit_job(kind: JobKind) -> LuaResult<u64> {
    let rt = get_runtime()?;
    if rt.shutting_down.load(Ordering::Acquire) {
        return Err(LuaError::runtime("weld runtime is shutting down"));
    }

    let id = rt.next_id.fetch_add(1, Ordering::Relaxed);
    let cancel = Arc::new(AtomicBool::new(false));
    if let Ok(mut map) = rt.active.lock() {
        map.insert(id, Arc::clone(&cancel));
    }

    let tx_guard = rt
        .job_tx
        .lock()
        .map_err(|_| LuaError::runtime("job sender mutex poisoned"))?;
    let Some(tx) = tx_guard.as_ref() else {
        return Err(LuaError::runtime("weld runtime already closed"));
    };

    match tx.try_send(Job { id, cancel, kind }) {
        Ok(()) => Ok(id),
        Err(TrySendError::Full(_)) => {
            if let Ok(mut map) = rt.active.lock() {
                map.remove(&id);
            }
            Err(LuaError::runtime("weld job queue is full"))
        }
        Err(TrySendError::Disconnected(_)) => {
            if let Ok(mut map) = rt.active.lock() {
                map.remove(&id);
            }
            Err(LuaError::runtime("weld worker pool disconnected"))
        }
    }
}

fn event_to_lua(lua: &Lua, ev: JobEvent) -> LuaResult<LuaTable> {
    let tbl = lua.create_table()?;
    tbl.set("id", ev.id)?;
    match ev.payload {
        EventPayload::Grep(res) => {
            tbl.set("kind", "grep")?;
            tbl.set("ok", true)?;
            tbl.set("root", res.root)?;
            tbl.set("pattern", res.pattern)?;
            tbl.set("truncated", res.truncated)?;
            tbl.set("cancelled", res.cancelled)?;
            let matches_tbl = lua.create_table_with_capacity(res.matches.len(), 0)?;
            for (i, m) in res.matches.into_iter().enumerate() {
                let row = lua.create_table()?;
                row.set("path", m.path)?;
                row.set("line", m.line)?;
                row.set("column", m.column)?;
                row.set("end_column", m.end_column)?;
                row.set("text", m.text)?;
                matches_tbl.raw_set(i + 1, row)?;
            }
            tbl.set("matches", matches_tbl)?;
        }
        EventPayload::ReplacePreview(res) => {
            tbl.set("kind", "replace_preview")?;
            tbl.set("ok", true)?;
            tbl.set("total_matches", res.total_matches)?;
            tbl.set("truncated", res.truncated)?;
            tbl.set("cancelled", res.cancelled)?;
            tbl.set("errors", res.errors)?;
            tbl.set("message", res.message)?;
            let files = lua.create_table_with_capacity(res.files.len(), 0)?;
            for (i, file) in res.files.into_iter().enumerate() {
                let blocks = lua.create_table_with_capacity(file.blocks.len(), 0)?;
                for (j, found) in file.blocks.into_iter().enumerate() {
                    let block = lua.create_table()?;
                    block.set("line", found.line)?;
                    block.set("offset", found.offset)?;
                    block.set("text", lua.create_string(&found.text)?)?;
                    // Context lines have no spans.
                    if let Some(found) = found.spans {
                        let spans = lua.create_table_with_capacity(found.len(), 0)?;
                        for (k, found) in found.into_iter().enumerate() {
                            let span = lua.create_table()?;
                            span.set("start", found.start)?;
                            span.set("stop", found.end)?;
                            if let Some(text) = found.replacement {
                                span.set("replacement", lua.create_string(&text)?)?;
                            }
                            spans.raw_set(k + 1, span)?;
                        }
                        block.set("spans", spans)?;
                    }
                    blocks.raw_set(j + 1, block)?;
                }
                let row = lua.create_table()?;
                row.set("path", lua.create_string(&file.path)?)?;
                row.set("stamp", file.stamp)?;
                row.set("blocks", blocks)?;
                files.raw_set(i + 1, row)?;
            }
            tbl.set("files", files)?;
        }
        EventPayload::ReplaceApply(res) => {
            tbl.set("kind", "replace_apply")?;
            tbl.set("ok", true)?;
            tbl.set("files_changed", res.files_changed)?;
            tbl.set("replacements", res.replacements)?;
            // Path -> message.
            tbl.set("errors", res.errors.into_iter().collect::<HashMap<_, _>>())?;
            tbl.set("cancelled", res.cancelled)?;
        }
        EventPayload::GitStatusTree(map) => {
            tbl.set("kind", "git_status_tree")?;
            tbl.set("ok", true)?;
            // `root` stays nil outside a worktree.
            if let Some(map) = map {
                tbl.set("root", lua.create_string(&map.root)?)?;
                tbl.set("git_dir", lua.create_string(&map.git_dir)?)?;
                for (key, statuses) in [("entries", map.entries), ("parents", map.parents)] {
                    let out = lua.create_table_with_capacity(0, statuses.len())?;
                    for (path, code) in statuses {
                        out.set(lua.create_string(&path)?, code)?;
                    }
                    tbl.set(key, out)?;
                }
            }
        }
        EventPayload::ScanDirs(dirs) => {
            tbl.set("kind", "scan_dirs")?;
            tbl.set("ok", true)?;
            let out = lua.create_table_with_capacity(dirs.len(), 0)?;
            for (dir, entries) in dirs {
                let row = lua.create_table()?;
                row.set("path", dir)?;
                match entries {
                    Ok(entries) => row.set("entries", dir_entries_table(lua, entries)?)?,
                    Err(e) => row.set("error", e)?,
                }
                out.raw_push(row)?;
            }
            tbl.set("dirs", out)?;
        }
        EventPayload::TreeFind(found) => {
            tbl.set("kind", "tree_find")?;
            tbl.set("ok", true)?;
            let out = lua.create_table_with_capacity(found.len(), 0)?;
            for (path, is_dir, score) in found {
                let row = lua.create_table()?;
                row.set("path", lua.create_string(&path)?)?;
                row.set("is_dir", is_dir)?;
                row.set("score", score)?;
                out.raw_push(row)?;
            }
            tbl.set("found", out)?;
        }
        EventPayload::Done => {
            tbl.set("kind", "done")?;
            tbl.set("ok", true)?;
        }
        EventPayload::Lint(res) => {
            tbl.set("kind", "lint")?;
            tbl.set("ok", true)?;
            tbl.set("linter", res.linter)?;
            tbl.set("cancelled", res.cancelled)?;
            let diags = lua.create_table_with_capacity(res.diagnostics.len(), 0)?;
            for (i, d) in res.diagnostics.into_iter().enumerate() {
                let row = lua.create_table()?;
                row.set("lnum", d.lnum)?;
                row.set("end_lnum", d.end_lnum)?;
                row.set("col", d.col)?;
                row.set("end_col", d.end_col)?;
                row.set("severity", d.severity)?;
                row.set("source", d.source)?;
                if let Some(code) = d.code {
                    row.set("code", code)?;
                }
                row.set("message", d.message)?;
                diags.raw_set(i + 1, row)?;
            }
            tbl.set("diagnostics", diags)?;
        }
        EventPayload::Picker { done } => {
            tbl.set("kind", "picker")?;
            tbl.set("ok", true)?;
            tbl.set("progress", !done)?;
        }
        EventPayload::Error(msg) => {
            tbl.set("kind", "error")?;
            tbl.set("ok", false)?;
            tbl.set("error", msg)?;
        }
    }
    Ok(tbl)
}

fn dir_entries_table(lua: &Lua, entries: Vec<DirEntryItem>) -> LuaResult<LuaTable> {
    let out = lua.create_table_with_capacity(entries.len(), 0)?;
    for e in entries {
        let row = lua.create_table()?;
        row.set("name", lua.create_string(&e.name)?)?;
        row.set("path", lua.create_string(&e.path)?)?;
        row.set("is_dir", e.is_dir)?;
        if let Some(target) = e.link_to {
            row.set("link_to", lua.create_string(&target)?)?;
        }
        row.set("size", e.size)?;
        row.set("mtime", e.mtime)?;
        row.set("birthtime", e.birthtime)?;
        row.set("ignored", e.ignored)?;
        row.set("gitignored", e.gitignored)?;
        out.raw_push(row)?;
    }
    Ok(out)
}

fn snippet_table(lua: &Lua, entries: Vec<weld_core::SnippetEntry>) -> LuaResult<LuaTable> {
    let result = lua.create_table_with_capacity(entries.len(), 0)?;
    for entry in entries {
        let row = lua.create_table_with_capacity(0, 4)?;
        row.set("prefix", entry.prefix)?;
        row.set("body", entry.body)?;
        row.set("description", entry.description)?;
        row.set("source", entry.source)?;
        result.raw_push(row)?;
    }
    Ok(result)
}

#[mlua::lua_module]
fn weld_nvim(lua: &Lua) -> LuaResult<LuaTable> {
    guard_lua(|| {
        let exports = lua.create_table()?;
        exports.set(
            "scan_colors",
            lua.create_function(|lua, (lines, tailwind): (Vec<String>, Option<bool>)| {
                guard_lua(|| {
                    let spans = weld_core::scan_colors(&lines, tailwind.unwrap_or(true));
                    let result = lua.create_table_with_capacity(spans.len(), 0)?;
                    for span in spans {
                        let row = lua.create_table_with_capacity(0, 4)?;
                        row.set("line", span.line)?;
                        row.set("col", span.col)?;
                        row.set("end_col", span.end_col)?;
                        row.set("hex", span.hex)?;
                        row.set("fg", span.fg)?;
                        result.raw_push(row)?;
                    }
                    Ok(result)
                })
            })?,
        )?;
        exports.set(
            "render_markdown_html",
            lua.create_function(|_, markdown: String| {
                guard_lua(|| Ok(weld_core::render_markdown_html(&markdown)))
            })?,
        )?;
        exports.set(
            "snippets_for_ft",
            lua.create_function(|lua, (dirs, ft): (Vec<String>, String)| {
                guard_lua(|| {
                    let dirs: Vec<_> = dirs.into_iter().map(PathBuf::from).collect();
                    snippet_table(lua, weld_core::snippets_for_ft(&dirs, &ft))
                })
            })?,
        )?;
        exports.set(
            "snippets_preload",
            lua.create_function(|_, dirs: Vec<String>| {
                guard_lua(|| {
                    let dirs: Vec<_> = dirs.into_iter().map(PathBuf::from).collect();
                    std::thread::spawn(move || {
                        let _ = panic::catch_unwind(|| weld_core::snippets_for_ft(&dirs, "all"));
                    });
                    Ok(())
                })
            })?,
        )?;
        exports.set(
            "query_snippets",
            lua.create_function(
                |lua, (dirs, ft, prefix, limit): (Vec<String>, String, String, Option<usize>)| {
                    guard_lua(|| {
                        let dirs: Vec<_> = dirs.into_iter().map(PathBuf::from).collect();
                        snippet_table(
                            lua,
                            weld_core::query_snippets(&dirs, &ft, &prefix, limit.unwrap_or(50)),
                        )
                    })
                },
            )?,
        )?;

        exports.set(
            "version",
            lua.create_function(|_, ()| guard_lua(|| Ok(VERSION)))?,
        )?;

        exports.set(
            "ping",
            lua.create_function(|_, ()| guard_lua(|| Ok("pong")))?,
        )?;

        exports.set(
            "event_fd",
            lua.create_function(|_, ()| guard_lua(|| Ok(get_runtime()?.event_fd.as_raw_fd())))?,
        )?;

        exports.set(
            "clear_event_fd",
            lua.create_function(|_, ()| {
                guard_lua(|| {
                    let rt = get_runtime()?;
                    clear_eventfd(&rt.event_fd);
                    Ok(())
                })
            })?,
        )?;

        picker::export(lua, &exports)?;

        exports.set(
            "submit_grep",
            lua.create_function(
                |_, (root, pattern, max_results): (String, String, Option<usize>)| {
                    guard_lua(|| {
                        submit_job(JobKind::Grep {
                            root: PathBuf::from(root),
                            pattern,
                            max_results: max_results.unwrap_or(2_000),
                        })
                    })
                },
            )?,
        )?;

        exports.set(
            "submit_replace_preview",
            lua.create_function(|_, opts: LuaTable| {
                guard_lua(|| submit_job(JobKind::ReplacePreview(replace_options(&opts)?)))
            })?,
        )?;

        exports.set(
            "submit_replace_apply",
            lua.create_function(|_, opts: LuaTable| {
                guard_lua(|| submit_job(JobKind::ReplaceApply(replace_options(&opts)?)))
            })?,
        )?;

        exports.set(
            "submit_replace_edits",
            lua.create_function(|_, (root, files): (PathBuf, Vec<LuaTable>)| {
                guard_lua(|| {
                    let bytes = |value: LuaString| value.as_bytes().to_vec();
                    let mut edits = Vec::with_capacity(files.len());
                    for file in files {
                        let mut edit = FileEdits {
                            path: file.get("path")?,
                            stamp: file.get("stamp")?,
                            ..Default::default()
                        };
                        for row in file.get::<Option<Vec<LuaTable>>>("lines")?.unwrap_or_default() {
                            edit.lines.push((row.get(1)?, bytes(row.get(2)?), bytes(row.get(3)?)));
                        }
                        for row in file.get::<Option<Vec<LuaTable>>>("spans")?.unwrap_or_default() {
                            edit.spans.push((row.get(1)?, row.get(2)?, bytes(row.get(3)?)));
                        }
                        edits.push(edit);
                    }
                    submit_job(JobKind::ReplaceEdits { root, files: edits })
                })
            })?,
        )?;

        exports.set(
            "submit_git_status_tree",
            lua.create_function(|_, (root, untracked_all): (PathBuf, Option<bool>)| {
                guard_lua(|| {
                    submit_job(JobKind::GitStatusTree {
                        root,
                        untracked_all: untracked_all.unwrap_or(false),
                    })
                })
            })?,
        )?;

        exports.set(
            "submit_scan_dirs",
            lua.create_function(|_, dirs: Vec<PathBuf>| {
                guard_lua(|| submit_job(JobKind::ScanDirs(dirs)))
            })?,
        )?;

        exports.set(
            "submit_tree_find",
            lua.create_function(|_, opts: LuaTable| {
                guard_lua(|| {
                    submit_job(JobKind::TreeFind(TreeFindOptions {
                        root: opts.get("root")?,
                        term: opts.get("term")?,
                        dirs_only: opts.get::<Option<bool>>("dirs_only")?.unwrap_or(false),
                        show_all: opts.get::<Option<bool>>("show_all")?.unwrap_or(false),
                        fuzzy: opts.get::<Option<bool>>("fuzzy")?.unwrap_or(false),
                        limit: opts.get("limit")?,
                    }))
                })
            })?,
        )?;

        exports.set(
            "submit_copy_path",
            lua.create_function(|_, (src, dst): (PathBuf, PathBuf)| {
                guard_lua(|| submit_job(JobKind::CopyPath { src, dst }))
            })?,
        )?;

        exports.set(
            "submit_remove_path",
            lua.create_function(|_, path: PathBuf| {
                guard_lua(|| submit_job(JobKind::RemovePath(path)))
            })?,
        )?;

        exports.set(
            "submit_lint",
            lua.create_function(|_, opts: LuaTable| {
                guard_lua(|| {
                    let req = LintRequest {
                        linter: opts.get::<String>("linter")?,
                        executable: opts.get::<String>("executable")?,
                        path: PathBuf::from(opts.get::<String>("path")?),
                        cwd: PathBuf::from(opts.get::<String>("cwd")?),
                        content: opts.get::<Option<String>>("content")?,
                        extra_args: opts
                            .get::<Option<Vec<String>>>("args")?
                            .unwrap_or_default(),
                    };
                    submit_job(JobKind::Lint(req))
                })
            })?,
        )?;

        exports.set(
            "fuzzy_rank",
            lua.create_function(
                |lua, (query, items, limit): (String, Vec<String>, Option<usize>)| {
                    guard_lua(|| {
                        let ranked = fuzzy_rank(&query, &items, limit.unwrap_or(100));
                        let out = lua.create_table_with_capacity(ranked.len(), 0)?;
                        for (i, r) in ranked.into_iter().enumerate() {
                            let row = lua.create_table()?;
                            row.set("index", r.index + 1)?;
                            row.set("score", r.score)?;
                            row.set("text", r.text)?;
                            row.set("positions", r.positions)?;
                            out.raw_set(i + 1, row)?;
                        }
                        Ok(out)
                    })
                },
            )?,
        )?;

        exports.set(
            "load_theme",
            lua.create_function(|lua, path: String| {
                guard_lua(|| {
                    let data = load_theme(std::path::Path::new(&path));
                    let out = lua.create_table()?;
                    out.set("source", data.source)?;
                    out.set("is_light", data.is_light)?;

                    let pal = lua.create_table()?;
                    pal.set("accent", data.palette.accent)?;
                    pal.set("cursor", data.palette.cursor)?;
                    pal.set("foreground", data.palette.foreground)?;
                    pal.set("background", data.palette.background)?;
                    pal.set("selection_foreground", data.palette.selection_foreground)?;
                    pal.set("selection_background", data.palette.selection_background)?;
                    for (i, c) in data.palette.colors.into_iter().enumerate() {
                        pal.set(format!("color{i}"), c)?;
                    }
                    out.set("palette", pal)?;

                    let der = lua.create_table()?;
                    der.set("bg_subtle", data.derived.bg_subtle)?;
                    der.set("bg_surface", data.derived.bg_surface)?;
                    der.set("bg_float", data.derived.bg_float)?;
                    der.set("bg_accent", data.derived.bg_accent)?;
                    der.set("border", data.derived.border)?;
                    der.set("subtle", data.derived.subtle)?;
                    der.set("comment_fg", data.derived.comment_fg)?;
                    der.set("delimiter_fg", data.derived.delimiter_fg)?;
                    der.set("bracket_fg", data.derived.bracket_fg)?;
                    der.set("err_bg", data.derived.err_bg)?;
                    der.set("warn_bg", data.derived.warn_bg)?;
                    der.set("info_bg", data.derived.info_bg)?;
                    der.set("hint_bg", data.derived.hint_bg)?;
                    der.set("diff_add_bg", data.derived.diff_add_bg)?;
                    der.set("diff_change_bg", data.derived.diff_change_bg)?;
                    der.set("diff_delete_bg", data.derived.diff_delete_bg)?;
                    der.set("diff_text_bg", data.derived.diff_text_bg)?;
                    der.set("color_column", data.derived.color_column)?;
                    out.set("derived", der)?;
                    Ok(out)
                })
            })?,
        )?;

        exports.set(
            "list_dir",
            lua.create_function(|lua, (dir, show_hidden): (PathBuf, Option<bool>)| {
                guard_lua(|| {
                    let mut entries = list_dir(&dir).map_err(LuaError::runtime)?;
                    if !show_hidden.unwrap_or(true) {
                        entries.retain(|e| !e.name.starts_with(b"."));
                    }
                    dir_entries_table(lua, entries)
                })
            })?,
        )?;

        exports.set(
            "git_branch",
            lua.create_function(|_, path: String| {
                guard_lua(|| Ok(git_branch(std::path::Path::new(&path))))
            })?,
        )?;

        exports.set(
            "scan_todos",
            lua.create_function(|lua, text: String| {
                guard_lua(|| {
                    let hits = scan_todos(&text);
                    let out = lua.create_table_with_capacity(hits.len(), 0)?;
                    for (i, h) in hits.into_iter().enumerate() {
                        let row = lua.create_table()?;
                        row.set("line", h.line)?;
                        row.set("col", h.col)?;
                        row.set("end_col", h.end_col)?;
                        row.set("tag", h.tag)?;
                        out.raw_set(i + 1, row)?;
                    }
                    Ok(out)
                })
            })?,
        )?;

        exports.set(
            "store_read",
            lua.create_function(|_, path: String| {
                guard_lua(|| {
                    read_optional(std::path::Path::new(&path)).map_err(LuaError::runtime)
                })
            })?,
        )?;

        exports.set(
            "store_write",
            lua.create_function(|_, (path, content): (String, String)| {
                guard_lua(|| {
                    write_atomic(std::path::Path::new(&path), &content)
                        .map_err(LuaError::runtime)?;
                    Ok(true)
                })
            })?,
        )?;

        exports.set(
            "complete_set",
            lua.create_function(|lua, (id, items): (String, LuaTable)| {
                guard_lua(|| {
                    let keys = ItemKeys::new(lua)?;
                    let entries = items
                        .sequence_values::<LuaTable>()
                        .map(|item| item.map(|item| keys.entry(&item)))
                        .collect::<LuaResult<Vec<_>>>()?;
                    with_completion(|state| state.lists.insert(id, entries));
                    Ok(())
                })
            })?,
        )?;

        exports.set(
            "complete_rank",
            lua.create_function(
                |lua,
                 (line, col, ids, nearby, limit): (
                    LuaString,
                    usize,
                    Vec<String>,
                    LuaString,
                    usize,
                )| {
                    guard_lua(|| {
                        let found = with_completion(|state| {
                            let lists: Vec<&[complete::CompletionEntry]> = ids
                                .iter()
                                .map(|id| state.lists.get(id).map_or(&[][..], Vec::as_slice))
                                .collect();
                            complete::rank(
                                &lists,
                                &line.to_string_lossy(),
                                col,
                                &nearby.to_string_lossy(),
                                state.frecency.as_ref(),
                            )
                        });
                        let out = lua.create_table_with_capacity(found.len().min(limit), 0)?;
                        for (i, m) in found.into_iter().take(limit).enumerate() {
                            let row = lua.create_table()?;
                            row.raw_set(1, m.list + 1)?;
                            row.raw_set(2, m.index + 1)?;
                            row.raw_set(3, m.score)?;
                            row.raw_set(4, m.exact)?;
                            out.raw_set(i + 1, row)?;
                        }
                        Ok(out)
                    })
                },
            )?,
        )?;

        exports.set(
            "complete_offsets",
            lua.create_function(|_, (line, col, label): (LuaString, usize, LuaString)| {
                guard_lua(|| {
                    Ok(complete::matched_offsets(
                        &line.to_string_lossy(),
                        col,
                        &label.to_string_lossy(),
                    ))
                })
            })?,
        )?;

        exports.set(
            "complete_keyword",
            lua.create_function(|_, (line, col): (LuaString, usize)| {
                guard_lua(|| Ok(complete::keyword_range(&line.to_string_lossy(), col)))
            })?,
        )?;

        exports.set(
            "complete_edit_range",
            lua.create_function(|lua, (item, line, col): (LuaTable, LuaString, usize)| {
                guard_lua(|| {
                    let entry = ItemKeys::new(lua)?.entry(&item);
                    Ok(complete::edit_range(&entry, &line.to_string_lossy(), col))
                })
            })?,
        )?;

        exports.set(
            "complete_words",
            lua.create_function(|_, text: LuaString| {
                guard_lua(|| {
                    let text = text.to_string_lossy();
                    Ok(complete::words(&text)
                        .into_iter()
                        .map(str::to_string)
                        .collect::<Vec<_>>())
                })
            })?,
        )?;

        exports.set(
            "complete_frecency",
            lua.create_function(|_, path: String| {
                guard_lua(|| {
                    let loaded = complete::Frecency::load(std::path::Path::new(&path));
                    with_completion(|state| state.frecency = Some(loaded));
                    Ok(())
                })
            })?,
        )?;

        exports.set(
            "complete_access",
            lua.create_function(|lua, (path, item): (String, LuaTable)| {
                guard_lua(|| {
                    let entry = ItemKeys::new(lua)?.entry(&item);
                    // The write is synced to disk; keep that off the main loop.
                    thread::spawn(move || {
                        let _ = panic::catch_unwind(AssertUnwindSafe(|| {
                            let mut frecency =
                                complete::Frecency::load(std::path::Path::new(&path));
                            let _ = frecency.access(&entry);
                            with_completion(|state| state.frecency = Some(frecency));
                        }));
                    });
                    Ok(())
                })
            })?,
        )?;

        exports.set(
            "cancel",
            lua.create_function(|_, job_id: u64| {
                guard_lua(|| {
                    let rt = get_runtime()?;
                    let found = if let Ok(map) = rt.active.lock() {
                        if let Some(flag) = map.get(&job_id) {
                            flag.store(true, Ordering::Relaxed);
                            true
                        } else {
                            false
                        }
                    } else {
                        false
                    };
                    Ok(found)
                })
            })?,
        )?;

        exports.set(
            "drain",
            lua.create_function(|lua, max_items: Option<usize>| {
                guard_lua(|| {
                    let rt = get_runtime()?;
                    let cap = max_items.unwrap_or(64);
                    let events = lua.create_table()?;
                    let mut count = 0usize;
                    while count < cap {
                        match rt.event_rx.try_recv() {
                            Ok(ev) => {
                                count += 1;
                                events.raw_set(count, event_to_lua(lua, ev)?)?;
                            }
                            Err(_) => break,
                        }
                    }
                    let remaining = !rt.event_rx.is_empty();
                    Ok((events, remaining))
                })
            })?,
        )?;

        exports.set(
            "shutdown",
            lua.create_function(|_, ()| {
                guard_lua(|| {
                    if let Some(Ok(rt)) = RUNTIME.get() {
                        rt.shutting_down.store(true, Ordering::Release);
                        if let Ok(map) = rt.active.lock() {
                            for flag in map.values() {
                                flag.store(true, Ordering::Relaxed);
                            }
                        }
                        if let Ok(mut tx) = rt.job_tx.lock() {
                            tx.take();
                        }
                    }
                    Ok(())
                })
            })?,
        )?;

        Ok(exports)
    })
}
