//! Lua bindings for `weld_core::picker`: a shared corpus plus the jobs that fill and rank it.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::AtomicBool;

use mlua::prelude::*;
use weld_core::picker::{
    Corpus, Entry, MatchOptions, Pattern, Sort, WalkOptions, line_positions, stream_files, stream_grep,
};

use crate::{JobKind, guard_lua, submit_job};

pub enum Task {
    Files(Arc<Corpus>, WalkOptions),
    Grep(Arc<Corpus>, WalkOptions),
    Match(Arc<Corpus>, MatchOptions),
}

impl Task {
    pub fn run(self, cancel: &AtomicBool, notify: &(dyn Fn() + Sync)) -> Result<(), String> {
        match self {
            Task::Files(corpus, opts) => stream_files(&opts, &corpus, cancel, notify),
            Task::Grep(corpus, opts) => stream_grep(&opts, &corpus, cancel, notify),
            Task::Match(corpus, opts) => {
                corpus.run_match(&opts, cancel);
                Ok(())
            }
        }
    }
}

struct Handle(Arc<Corpus>);

fn walk_options(t: &LuaTable) -> LuaResult<WalkOptions> {
    let flag = |k: &str| Ok::<_, LuaError>(t.get::<Option<bool>>(k)?.unwrap_or(false));
    let list = |k: &str| Ok::<_, LuaError>(t.get::<Option<Vec<String>>>(k)?.unwrap_or_default());
    Ok(WalkOptions {
        cwd: PathBuf::from(t.get::<String>("cwd")?),
        paths: list("paths")?.into_iter().map(PathBuf::from).collect(),
        hidden: flag("hidden")?,
        ignored: flag("ignored")?,
        follow: flag("follow")?,
        globs: list("globs")?,
        types: list("types")?,
        pattern: t.get::<Option<String>>("pattern")?.unwrap_or_default(),
        fixed: flag("fixed")?,
        word: flag("word")?,
        case_sensitive: t.get("case_sensitive")?,
        symlinks: flag("symlinks")?,
        limit: t.get::<Option<usize>>("limit")?.unwrap_or(0),
    })
}

fn match_options(t: &LuaTable) -> LuaResult<MatchOptions> {
    let sort = match t.get::<Option<String>>("sort")?.as_deref() {
        Some("index") => Sort::Index,
        Some("score") => Sort::Score,
        _ => Sort::ScoreLen,
    };
    Ok(MatchOptions {
        pattern: t.get::<Option<String>>("pattern")?.unwrap_or_default(),
        sort,
        sort_empty: t.get::<Option<bool>>("sort_empty")?.unwrap_or(false),
    })
}

impl LuaUserData for Handle {
    fn add_methods<M: LuaUserDataMethods<Self>>(methods: &mut M) {
        // Three parallel lists: texts, is_file, score_add.
        methods.add_method(
            "push",
            |_, this, (texts, files, adds): (Vec<LuaString>, Vec<bool>, Vec<f32>)| {
                guard_lua(|| {
                    let entries = texts
                        .iter()
                        .zip(files.into_iter().zip(adds))
                        .map(|(text, (is_file, add))| {
                            Entry::new(text.as_bytes().to_vec(), is_file, add)
                        })
                        .collect();
                    Ok(this.0.extend(entries))
                })
            },
        );
        // File paths separated by NUL or newline, e.g. raw `git ls-files -z` output.
        methods.add_method("push_paths", |_, this, data: LuaString| {
            guard_lua(|| {
                let bytes = data.as_bytes();
                let entries = bytes
                    .split(|b| *b == 0 || *b == b'\n')
                    .filter(|p| !p.is_empty())
                    .map(|p| Entry::file(p.to_vec()))
                    .collect();
                Ok(this.0.extend(entries))
            })
        });
        // Values of an extra field (`false` = missing), one per entry, for `field:pattern` terms.
        methods.add_method("set_field", |_, this, (name, values): (String, Vec<LuaValue>)| {
            guard_lua(|| {
                let values = values
                    .into_iter()
                    .map(|v| match v {
                        LuaValue::String(s) => Some(s.as_bytes().to_vec()),
                        _ => None,
                    })
                    .collect();
                this.0.set_field(name, values);
                Ok(())
            })
        });
        methods.add_method("total", |_, this, ()| guard_lua(|| Ok(this.0.len())));
        methods.add_method("count", |_, this, ()| guard_lua(|| Ok(this.0.count())));
        methods.add_method("at", |_, this, rank: usize| {
            guard_lua(|| Ok(rank.checked_sub(1).and_then(|r| this.0.at(r)).map(|i| i + 1)))
        });
        // text, file_len, line, col, end_col
        methods.add_method("get", |lua, this, index: usize| {
            guard_lua(|| {
                let Some(e) = index.checked_sub(1).and_then(|i| this.0.get(i)) else {
                    return Ok(LuaMultiValue::new());
                };
                let text = lua.create_string(&e.text)?;
                (text, e.file_len, e.line, e.col, e.end_col).into_lua_multi(lua)
            })
        });
        methods.add_method("match_now", |_, this, opts: LuaTable| {
            guard_lua(|| Ok(this.0.run_match(&match_options(&opts)?, &AtomicBool::new(false))))
        });
        methods.add_method("submit_match", |_, this, opts: LuaTable| {
            guard_lua(|| {
                let task = Task::Match(Arc::clone(&this.0), match_options(&opts)?);
                submit_job(JobKind::Picker(task))
            })
        });
        methods.add_method("submit_files", |_, this, opts: LuaTable| {
            guard_lua(|| {
                let task = Task::Files(Arc::clone(&this.0), walk_options(&opts)?);
                submit_job(JobKind::Picker(task))
            })
        });
        methods.add_method("submit_grep", |_, this, opts: LuaTable| {
            guard_lua(|| {
                let task = Task::Grep(Arc::clone(&this.0), walk_options(&opts)?);
                submit_job(JobKind::Picker(task))
            })
        });
    }
}

pub fn export(lua: &Lua, exports: &LuaTable) -> LuaResult<()> {
    exports.set(
        "picker_corpus",
        lua.create_function(|_, ()| guard_lua(|| Ok(Handle(Arc::new(Corpus::default())))))?,
    )?;
    // Byte offsets (0-based) of the terms of `pattern` that apply to `field` in `text`.
    exports.set(
        "picker_positions",
        lua.create_function(
            |_, (pattern, text, field, is_file): (String, LuaString, Option<String>, bool)| {
                guard_lua(|| {
                    let p = Pattern::parse(&pattern);
                    Ok(p.positions(&text.as_bytes(), field.as_deref(), is_file))
                })
            },
        )?,
    )?;
    // 1-based byte columns matched by grep options in a line.
    exports.set(
        "picker_line_positions",
        lua.create_function(|_, (opts, line): (LuaTable, LuaString)| {
            guard_lua(|| {
                line_positions(&walk_options(&opts)?, &line.as_bytes()).map_err(LuaError::runtime)
            })
        })?,
    )?;
    // Fields used by `pattern`, and the line/col of a typed `file:line:col`.
    exports.set(
        "picker_pattern",
        lua.create_function(|_, pattern: String| {
            guard_lua(|| {
                let p = Pattern::parse(&pattern);
                Ok((p.fields(), p.pos.map(|x| x.0), p.pos.map(|x| x.1)))
            })
        })?,
    )
}
