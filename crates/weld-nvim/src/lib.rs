use std::collections::HashMap;
use std::os::fd::{AsRawFd, OwnedFd};
use std::panic::{self, AssertUnwindSafe};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread;

use crossbeam_channel::{Receiver, Sender, TrySendError};
use mlua::prelude::*;
use rustix::event::{EventfdFlags, eventfd};
use rustix::io::{read, write};
use weld_core::{FilesResult, GrepResult, VERSION, fuzzy_rank, grep_files, list_files};

const JOB_QUEUE_CAP: usize = 64;
const EVENT_QUEUE_CAP: usize = 256;
const WORKER_THREADS: usize = 4;

enum JobKind {
    ListFiles {
        root: PathBuf,
        max_results: usize,
    },
    Grep {
        root: PathBuf,
        pattern: String,
        max_results: usize,
    },
}

struct Job {
    id: u64,
    cancel: Arc<AtomicBool>,
    kind: JobKind,
}

enum EventPayload {
    Files(FilesResult),
    Grep(GrepResult),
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
    shutting_down: AtomicBool,
}

static RUNTIME: OnceLock<Result<Runtime, String>> = OnceLock::new();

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

        for idx in 0..WORKER_THREADS {
            let rx = job_rx.clone();
            let tx = event_tx.clone();
            let efd_clone = Arc::clone(&efd);
            let active_clone = Arc::clone(&active);
            thread::Builder::new()
                .name(format!("weld-worker-{idx}"))
                .spawn(move || {
                    while let Ok(job) = rx.recv() {
                        let job_id = job.id;
                        let cancel = Arc::clone(&job.cancel);
                        let outcome = panic::catch_unwind(AssertUnwindSafe(|| match job.kind {
                            JobKind::ListFiles { root, max_results } => {
                                match list_files(&root, max_results, &cancel) {
                                    Ok(r) => EventPayload::Files(r),
                                    Err(e) => EventPayload::Error(e),
                                }
                            }
                            JobKind::Grep {
                                root,
                                pattern,
                                max_results,
                            } => match grep_files(&root, &pattern, max_results, &cancel) {
                                Ok(r) => EventPayload::Grep(r),
                                Err(e) => EventPayload::Error(e),
                            },
                        }));

                        if let Ok(mut map) = active_clone.lock() {
                            map.remove(&job_id);
                        }

                        let payload = match outcome {
                            Ok(p) => p,
                            Err(_) => EventPayload::Error("worker panicked".to_string()),
                        };

                        let _ = tx.try_send(JobEvent {
                            id: job_id,
                            payload,
                        });
                        signal_eventfd(&efd_clone);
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
            shutting_down: AtomicBool::new(false),
        })
    });

    res.as_ref().map_err(|e| LuaError::runtime(e.clone()))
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
        EventPayload::Files(res) => {
            tbl.set("kind", "files")?;
            tbl.set("ok", true)?;
            tbl.set("root", res.root)?;
            tbl.set("files", res.files)?;
            tbl.set("truncated", res.truncated)?;
            tbl.set("cancelled", res.cancelled)?;
        }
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
        EventPayload::Error(msg) => {
            tbl.set("kind", "error")?;
            tbl.set("ok", false)?;
            tbl.set("error", msg)?;
        }
    }
    Ok(tbl)
}

#[mlua::lua_module]
fn weld_nvim(lua: &Lua) -> LuaResult<LuaTable> {
    guard_lua(|| {
        let exports = lua.create_table()?;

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

        exports.set(
            "submit_files",
            lua.create_function(|_, (root, max_results): (String, Option<usize>)| {
                guard_lua(|| {
                    submit_job(JobKind::ListFiles {
                        root: PathBuf::from(root),
                        max_results: max_results.unwrap_or(50_000),
                    })
                })
            })?,
        )?;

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
