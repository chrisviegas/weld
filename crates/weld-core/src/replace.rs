//! Project-wide search and replace with ripgrep's semantics (same crates, flags and messages).
use std::ffi::OsStr;
use std::fs;
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use grep_matcher::{Captures, Matcher as GrepMatcher};
use grep_pcre2::RegexMatcherBuilder as Pcre2Builder;
use grep_regex::{RegexMatcher, RegexMatcherBuilder};
use grep_searcher::{
    BinaryDetection, Searcher, SearcherBuilder, Sink, SinkContext, SinkContextKind, SinkMatch,
};
use ignore::overrides::OverrideBuilder;
use ignore::types::TypesBuilder;
use ignore::{WalkBuilder, WalkState};

use crate::store::overwrite;

#[derive(Debug, Clone, Default)]
pub struct ReplaceOptions {
    pub root: PathBuf,
    pub pattern: String,
    pub replacement: Option<String>,
    pub globs: Vec<String>,
    /// ripgrep command line flags.
    pub flags: Vec<String>,
    /// Files and directories to search, relative to `root`; all of `root` when empty.
    pub paths: Vec<String>,
    /// Searched instead of the file system.
    pub text: Option<Vec<u8>>,
    /// Stop after this many matches; 0 is no limit.
    pub max_matches: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Span {
    pub start: usize,
    pub end: usize,
    pub replacement: Option<Vec<u8>>,
}

/// One matched block (several lines with `--multiline`) or one context line.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FoundLines {
    pub line: u64,
    pub offset: u64,
    pub text: Vec<u8>,
    /// `None` for context.
    pub spans: Option<Vec<Span>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FoundFile {
    pub path: Vec<u8>,
    pub stamp: String,
    pub blocks: Vec<FoundLines>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ReplacePreviewResult {
    pub files: Vec<FoundFile>,
    pub total_matches: usize,
    pub truncated: bool,
    pub cancelled: bool,
    pub errors: Vec<String>,
    /// Set for `--help`: text to show instead of results.
    pub message: Option<&'static str>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ReplaceApplyResult {
    pub files_changed: usize,
    pub replacements: usize,
    /// Path and message.
    pub errors: Vec<(String, String)>,
    pub cancelled: bool,
}

/// Edits of one file: whole lines, checked against their old text, or byte ranges, checked
/// against the stamp.
#[derive(Debug, Clone, Default)]
pub struct FileEdits {
    pub path: PathBuf,
    pub stamp: Option<String>,
    pub lines: Vec<(usize, Vec<u8>, Vec<u8>)>,
    pub spans: Vec<(usize, usize, Vec<u8>)>,
}

const HELP: &str = "\
Supported ripgrep flags:

  -i, --ignore-case            -s, --case-sensitive       -S, --smart-case
  -F, --fixed-strings          -w, --word-regexp          -x, --line-regexp
  -U, --multiline              --multiline-dotall         --crlf
  -v, --invert-match           --no-unicode               -a, --text
  -A, --after-context=NUM      -B, --before-context=NUM   -C, --context=NUM
  -g, --glob=GLOB              --iglob=GLOB               --glob-case-insensitive
  -t, --type=TYPE              -T, --type-not=TYPE        --type-add=SPEC
  -., --hidden                 --no-ignore                --no-ignore-vcs
  --no-ignore-dot              --no-ignore-parent         --no-ignore-global
  --no-ignore-exclude          --no-require-git           -u, --unrestricted
  -L, --follow                 -d, --max-depth=NUM        --max-filesize=NUM[KMG]
  -m, --max-count=NUM          --one-file-system          -r, --replace=TEXT
  -P, --pcre2                  --engine=ENGINE (default, pcre2, auto)
  --ignore-file=PATH           --sort=KEY                 --sortr=KEY (path, modified, accessed, created)";

const SHORT_FLAGS: &[(char, &str)] = &[
    ('i', "ignore-case"),
    ('s', "case-sensitive"),
    ('S', "smart-case"),
    ('F', "fixed-strings"),
    ('w', "word-regexp"),
    ('x', "line-regexp"),
    ('U', "multiline"),
    ('v', "invert-match"),
    ('a', "text"),
    ('A', "after-context"),
    ('B', "before-context"),
    ('C', "context"),
    ('g', "glob"),
    ('t', "type"),
    ('T', "type-not"),
    ('.', "hidden"),
    ('u', "unrestricted"),
    ('L', "follow"),
    ('d', "max-depth"),
    ('m', "max-count"),
    ('r', "replace"),
    ('P', "pcre2"),
    ('n', "line-number"),
    ('H', "with-filename"),
    ('h', "help"),
];

const VALUE_FLAGS: &[&str] = &[
    "after-context",
    "before-context",
    "context",
    "glob",
    "iglob",
    "type",
    "type-not",
    "type-add",
    "max-depth",
    "max-filesize",
    "max-count",
    "replace",
    "ignore-file",
    "sort",
    "sortr",
    "engine",
];

#[derive(Clone, Copy, PartialEq)]
enum Engine {
    Default,
    Pcre2,
    Auto,
}

/// Run `$body` with `$matcher` compiled by the engine the flags ask for.
macro_rules! with_matcher {
    ($flags:expr, $pattern:expr, |$matcher:ident| $body:expr) => {
        match $flags.default_matcher($pattern) {
            Some(Ok($matcher)) => $body,
            Some(Err(e)) if $flags.engine == Engine::Default => Err(e),
            failed => match $flags.pcre2.build($pattern) {
                Ok($matcher) => $body,
                Err(e) => Err(match failed {
                    Some(Err(first)) => format!("{first}\n\nPCRE2 regex engine error:\nrg: {e}"),
                    _ => format!("rg: {e}"),
                }),
            },
        }
    };
}

struct Flags {
    engine: Engine,
    regex: RegexMatcherBuilder,
    pcre2: Pcre2Builder,
    searcher: SearcherBuilder,
    multiline: bool,
    replacement: Option<String>,
    before: usize,
    after: usize,
    text: bool,
    help: bool,
    globs: Vec<(String, bool)>,
    globs_ignore_case: bool,
    types: TypesBuilder,
    hidden: bool,
    no_ignore_vcs: bool,
    no_ignore_dot: bool,
    no_ignore_parent: bool,
    no_ignore_global: bool,
    no_ignore_exclude: bool,
    require_git: bool,
    unrestricted: usize,
    follow: bool,
    max_depth: Option<usize>,
    max_filesize: Option<u64>,
    same_file_system: bool,
    ignore_files: Vec<String>,
    sort: Option<fn(&fs::Metadata) -> io::Result<SystemTime>>,
    reverse: bool,
}

fn number(flag: &str, value: &str) -> Result<usize, String> {
    value
        .parse()
        .map_err(|_| format!("rg: error parsing flag --{flag}: value is not a valid number: {value}"))
}

impl Flags {
    fn parse(opts: &ReplaceOptions) -> Result<Flags, String> {
        let mut types = TypesBuilder::new();
        types.add_defaults();
        let mut flags = Flags {
            engine: Engine::Default,
            regex: RegexMatcherBuilder::new(),
            pcre2: Pcre2Builder::new(),
            searcher: SearcherBuilder::new(),
            multiline: false,
            replacement: opts.replacement.clone(),
            before: 0,
            after: 0,
            text: false,
            help: false,
            globs: Vec::new(),
            globs_ignore_case: false,
            types,
            hidden: false,
            no_ignore_vcs: false,
            no_ignore_dot: false,
            no_ignore_parent: false,
            no_ignore_global: false,
            no_ignore_exclude: false,
            require_git: true,
            unrestricted: 0,
            follow: false,
            max_depth: None,
            max_filesize: None,
            same_file_system: false,
            ignore_files: Vec::new(),
            sort: None,
            reverse: false,
        };
        flags.regex.multi_line(true);
        flags
            .pcre2
            .multi_line(true)
            .utf(true)
            .ucp(true)
            .jit_if_available(true)
            .max_jit_stack_size(Some(10 << 20));

        let mut args = opts.flags.iter();
        while let Some(arg) = args.next() {
            if let Some(long) = arg.strip_prefix("--") {
                let (name, inline) = match long.split_once('=') {
                    Some((name, value)) => (name, Some(value.to_string())),
                    None => (long, None),
                };
                let value = match inline {
                    None if VALUE_FLAGS.contains(&name) => args.next().cloned(),
                    inline => inline,
                };
                flags.set(name, value)?;
            } else if let Some(shorts) = arg.strip_prefix('-').filter(|s| !s.is_empty()) {
                for (at, short) in shorts.char_indices() {
                    let name = SHORT_FLAGS
                        .iter()
                        .find(|(c, _)| *c == short)
                        .map(|(_, name)| *name)
                        .ok_or_else(|| format!("rg: unrecognized flag -{short}"))?;
                    if VALUE_FLAGS.contains(&name) {
                        let rest = &shorts[at + short.len_utf8()..];
                        let rest = rest.strip_prefix('=').unwrap_or(rest);
                        let value = if rest.is_empty() {
                            args.next().cloned()
                        } else {
                            Some(rest.to_string())
                        };
                        flags.set(name, value)?;
                        break;
                    }
                    flags.set(name, None)?;
                }
            } else {
                return Err(format!("rg: unexpected argument in flags: {arg}"));
            }
        }
        flags.globs.extend(opts.globs.iter().map(|g| (g.clone(), false)));
        Ok(flags)
    }

    fn set(&mut self, name: &str, value: Option<String>) -> Result<(), String> {
        if VALUE_FLAGS.contains(&name) {
            let value = value.ok_or_else(|| format!("rg: missing value for flag --{name}"))?;
            match name {
                "after-context" => self.after = number(name, &value)?,
                "before-context" => self.before = number(name, &value)?,
                "context" => {
                    self.before = number(name, &value)?;
                    self.after = self.before;
                }
                "glob" => self.globs.push((value, false)),
                "iglob" => self.globs.push((value, true)),
                "type" => {
                    self.types.select(&value);
                }
                "type-not" => {
                    self.types.negate(&value);
                }
                "type-add" => {
                    self.types.add_def(&value).map_err(|e| format!("rg: {e}"))?;
                }
                "max-depth" => self.max_depth = Some(number(name, &value)?),
                "max-filesize" => {
                    let digits = value.trim_end_matches(['K', 'M', 'G']);
                    let shift = match &value[digits.len()..] {
                        "" => 0,
                        "K" => 10,
                        "M" => 20,
                        "G" => 30,
                        _ => return Err(format!("rg: error parsing flag --{name}: invalid size: {value}")),
                    };
                    self.max_filesize = Some((number(name, digits)? as u64).saturating_mul(1 << shift));
                }
                "max-count" => {
                    self.searcher.max_matches(Some(number(name, &value)? as u64));
                }
                "ignore-file" => self.ignore_files.push(value),
                "sort" | "sortr" => {
                    self.sort = match value.as_str() {
                        "none" | "path" => None,
                        "modified" => Some(fs::Metadata::modified),
                        "accessed" => Some(fs::Metadata::accessed),
                        "created" => Some(fs::Metadata::created),
                        _ => return Err(format!("rg: error parsing flag --{name}: choice '{value}' is unrecognized")),
                    };
                    self.reverse = name == "sortr" && value != "none";
                }
                "engine" => {
                    self.engine = match value.as_str() {
                        "default" => Engine::Default,
                        "pcre2" => Engine::Pcre2,
                        "auto" => Engine::Auto,
                        _ => return Err(format!("rg: error parsing flag --engine: unrecognized regex engine '{value}'")),
                    }
                }
                _ => self.replacement = Some(value),
            }
            return Ok(());
        }
        match name {
            "ignore-case" => {
                self.regex.case_insensitive(true).case_smart(false);
                self.pcre2.caseless(true).case_smart(false);
            }
            "case-sensitive" => {
                self.regex.case_insensitive(false).case_smart(false);
                self.pcre2.caseless(false).case_smart(false);
            }
            "smart-case" => {
                self.regex.case_insensitive(false).case_smart(true);
                self.pcre2.caseless(false).case_smart(true);
            }
            "fixed-strings" | "no-fixed-strings" => {
                self.regex.fixed_strings(name == "fixed-strings");
                self.pcre2.fixed_strings(name == "fixed-strings");
            }
            "word-regexp" => {
                self.regex.word(true).whole_line(false);
                self.pcre2.word(true).whole_line(false);
            }
            "line-regexp" => {
                self.regex.whole_line(true).word(false);
                self.pcre2.whole_line(true).word(false);
            }
            "pcre2" => self.engine = Engine::Pcre2,
            "auto-hybrid-regex" => self.engine = Engine::Auto,
            "no-pcre2" | "no-auto-hybrid-regex" => self.engine = Engine::Default,
            "multiline" => self.multiline = true,
            "no-multiline" => self.multiline = false,
            "multiline-dotall" => {
                self.regex.dot_matches_new_line(true);
                self.pcre2.dotall(true);
            }
            "crlf" => {
                self.regex.crlf(true);
                self.pcre2.crlf(true);
            }
            "no-unicode" => {
                self.regex.unicode(false);
                self.pcre2.utf(false).ucp(false);
            }
            "invert-match" => {
                self.searcher.invert_match(true);
            }
            "text" => self.text = true,
            "glob-case-insensitive" => self.globs_ignore_case = true,
            "hidden" => self.hidden = true,
            "no-hidden" => self.hidden = false,
            "no-ignore" => {
                self.no_ignore_vcs = true;
                self.no_ignore_dot = true;
                self.no_ignore_parent = true;
                self.no_ignore_global = true;
                self.no_ignore_exclude = true;
            }
            "no-ignore-vcs" => self.no_ignore_vcs = true,
            "no-ignore-dot" => self.no_ignore_dot = true,
            "no-ignore-parent" => self.no_ignore_parent = true,
            "no-ignore-global" => self.no_ignore_global = true,
            "no-ignore-exclude" => self.no_ignore_exclude = true,
            "no-require-git" => self.require_git = false,
            "unrestricted" => {
                self.unrestricted += 1;
                match self.unrestricted {
                    1 => self.set("no-ignore", None)?,
                    2 => self.hidden = true,
                    _ => self.text = true,
                }
            }
            "follow" => self.follow = true,
            "one-file-system" => self.same_file_system = true,
            "help" => self.help = true,
            "line-number" | "with-filename" => {}
            _ => return Err(format!("rg: unrecognized flag --{name}")),
        }
        Ok(())
    }

    /// `None` when only PCRE2 is asked for.
    fn default_matcher(&mut self, pattern: &str) -> Option<Result<RegexMatcher, String>> {
        if self.engine == Engine::Pcre2 {
            return None;
        }
        if !self.multiline {
            self.regex.line_terminator(Some(b'\n'));
        }
        Some(self.regex.build(pattern).map_err(|e| {
            let e = format!("rg: {e}");
            if self.engine == Engine::Default && (e.contains("backreferences") || e.contains("look-around")) {
                return format!(
                    "{e}\n\nConsider enabling PCRE2 with the --pcre2 flag, which can handle backreferences\n\
                     and look-around."
                );
            }
            if e.contains("literal \"\\n\" is not allowed") {
                format!(
                    "{e}\n\nConsider enabling multiline mode with the --multiline flag (or -U for short).\n\
                     When multiline mode is enabled, new line characters can be matched."
                )
            } else {
                e
            }
        }))
    }

    fn searcher(&mut self) -> Searcher {
        let binary = if self.text {
            BinaryDetection::none()
        } else {
            BinaryDetection::quit(0)
        };
        self.searcher
            .multi_line(self.multiline)
            .binary_detection(binary)
            .before_context(self.before)
            .after_context(self.after)
            .build()
    }

    fn walker(&self, root: &Path, paths: &[String]) -> Result<WalkBuilder, String> {
        let mut walk = match paths.split_first() {
            None => WalkBuilder::new(root),
            Some((first, rest)) => {
                let mut walk = WalkBuilder::new(root.join(first));
                for path in rest {
                    walk.add(root.join(path));
                }
                walk
            }
        };
        let mut overrides = OverrideBuilder::new(root);
        for (glob, ignore_case) in &self.globs {
            overrides
                .case_insensitive(*ignore_case || self.globs_ignore_case)
                .map_err(|e| format!("rg: {e}"))?;
            overrides.add(glob).map_err(|e| format!("rg: {e}"))?;
        }
        walk.current_dir(root)
            .overrides(overrides.build().map_err(|e| format!("rg: {e}"))?)
            .types(self.types.build().map_err(|e| format!("rg: {e}"))?)
            .hidden(!self.hidden)
            .parents(!self.no_ignore_parent)
            .ignore(!self.no_ignore_dot)
            .git_ignore(!self.no_ignore_vcs)
            .git_global(!self.no_ignore_vcs && !self.no_ignore_global)
            .git_exclude(!self.no_ignore_vcs && !self.no_ignore_exclude)
            .require_git(self.require_git)
            .follow_links(self.follow)
            .max_depth(self.max_depth)
            .max_filesize(self.max_filesize)
            .same_file_system(self.same_file_system);
        if !self.no_ignore_dot {
            walk.add_custom_ignore_filename(".rgignore");
        }
        for file in &self.ignore_files {
            if let Some(e) = walk.add_ignore(root.join(file)) {
                return Err(format!("rg: {e}"));
            }
        }
        Ok(walk)
    }
}

/// Identifies a version of a file; empty when it cannot be read.
fn stamp(path: &Path) -> String {
    let Ok(meta) = fs::metadata(path) else {
        return String::new();
    };
    let modified = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_nanos());
    format!("{}:{modified}", meta.len())
}

struct Collect<'a, M: GrepMatcher> {
    matcher: &'a M,
    replacement: Option<&'a [u8]>,
    /// Stop once this many matches were seen; 0 is no limit.
    limit: usize,
    caps: M::Captures,
    count: usize,
    binary: bool,
    blocks: Vec<FoundLines>,
}

impl<'a, M: GrepMatcher> Collect<'a, M> {
    fn new(matcher: &'a M, replacement: Option<&'a [u8]>, limit: usize) -> Self {
        Collect {
            matcher,
            replacement,
            limit,
            caps: matcher.new_captures().ok().expect("regex captures"),
            count: 0,
            binary: false,
            blocks: Vec::new(),
        }
    }

    fn push(&mut self, line: Option<u64>, offset: u64, text: &[u8], spans: Option<Vec<Span>>) {
        let text = text.strip_suffix(b"\n").unwrap_or(text);
        self.blocks.push(FoundLines {
            line: line.unwrap_or(0),
            offset,
            text: text.to_vec(),
            spans,
        });
    }
}

impl<M: GrepMatcher> Sink for Collect<'_, M> {
    type Error = io::Error;

    fn matched(&mut self, searcher: &Searcher, found: &SinkMatch<'_>) -> Result<bool, io::Error> {
        let range = found.bytes_range_in_buffer();
        let mut spans = Vec::new();
        if !searcher.invert_match() {
            // As ripgrep: a line is matched without its terminator, a multiline block with some
            // of the text after it, for look-ahead.
            let hay = if searcher.multi_line_with_matcher(self.matcher) {
                &found.buffer()[..found.buffer().len().min(range.end + 128)]
            } else {
                let bytes = &found.buffer()[..range.end];
                bytes.strip_suffix(b"\n").unwrap_or(bytes)
            };
            let (matcher, replacement) = (self.matcher, self.replacement);
            matcher
                .captures_iter_at(hay, range.start, &mut self.caps, |caps| {
                    let Some(whole) = caps.get(0).filter(|m| m.start() < range.end) else {
                        return false;
                    };
                    spans.push(Span {
                        start: whole.start() - range.start,
                        end: whole.end().min(range.end) - range.start,
                        replacement: replacement.map(|replacement| {
                            let mut text = Vec::new();
                            caps.interpolate(|name| matcher.capture_index(name), hay, replacement, &mut text);
                            text
                        }),
                    });
                    true
                })
                .map_err(|e| io::Error::other(e.to_string()))?;
        }
        self.count += spans.len();
        self.push(found.line_number(), found.absolute_byte_offset(), found.bytes(), Some(spans));
        Ok(self.limit == 0 || self.count < self.limit)
    }

    fn context(&mut self, _: &Searcher, found: &SinkContext<'_>) -> Result<bool, io::Error> {
        if *found.kind() != SinkContextKind::Other {
            self.push(found.line_number(), found.absolute_byte_offset(), found.bytes(), None);
        }
        Ok(true)
    }

    fn binary_data(&mut self, _: &Searcher, _: u64) -> Result<bool, io::Error> {
        self.binary = true;
        Ok(false)
    }
}

/// Call `visit` for every candidate file, from several threads, until it returns `false`.
/// Paths are shown the way ripgrep prints them. Returns walk errors.
fn walk_files(
    flags: &Flags,
    opts: &ReplaceOptions,
    cancel: &AtomicBool,
    visit: impl Fn(&Path, Vec<u8>, &mut Searcher) -> bool + Sync,
    searcher: &Searcher,
) -> Result<Vec<String>, String> {
    let errors = Mutex::new(Vec::new());
    let threads = std::thread::available_parallelism().map_or(1, |n| n.get().min(12));
    let mut walker = flags.walker(&opts.root, &opts.paths)?;
    walker.threads(threads).build_parallel().run(|| {
        let mut searcher = searcher.clone();
        let (errors, visit) = (&errors, &visit);
        Box::new(move |entry| {
            if cancel.load(Ordering::Relaxed) {
                return WalkState::Quit;
            }
            let entry = match entry {
                Ok(entry) => entry,
                Err(e) => {
                    let root = format!("{}/", opts.root.display());
                    errors.lock().unwrap().push(format!("rg: {e}").replace(&root, ""));
                    return WalkState::Continue;
                }
            };
            if !entry.file_type().is_some_and(|t| t.is_file()) {
                return WalkState::Continue;
            }
            let path = entry.path();
            let shown = path.strip_prefix(&opts.root).unwrap_or(path);
            if visit(path, shown.as_os_str().as_bytes().to_vec(), &mut searcher) {
                WalkState::Continue
            } else {
                WalkState::Quit
            }
        })
    });
    Ok(errors.into_inner().unwrap())
}

/// Every match, with its replacement when there is one. Writes nothing.
pub fn preview_replace(opts: &ReplaceOptions, cancel: &AtomicBool) -> Result<ReplacePreviewResult, String> {
    let mut flags = Flags::parse(opts)?;
    if flags.help {
        return Ok(ReplacePreviewResult {
            message: Some(HELP),
            ..Default::default()
        });
    }
    with_matcher!(flags, &opts.pattern, |matcher| preview_with(opts, flags, matcher, cancel))
}

fn preview_with<M: GrepMatcher + Sync>(
    opts: &ReplaceOptions,
    mut flags: Flags,
    matcher: M,
    cancel: &AtomicBool,
) -> Result<ReplacePreviewResult, String> {
    let mut searcher = flags.searcher();
    let replacement = flags.replacement.as_ref().map(|r| r.as_bytes());

    if let Some(text) = &opts.text {
        let mut found = Collect::new(&matcher, replacement, 0);
        searcher
            .search_slice(&matcher, text, &mut found)
            .map_err(|e| format!("rg: {e}"))?;
        let mut result = ReplacePreviewResult {
            total_matches: found.count,
            ..Default::default()
        };
        if !found.blocks.is_empty() {
            result.files.push(FoundFile {
                path: Vec::new(),
                stamp: String::new(),
                blocks: found.blocks,
            });
        }
        return Ok(result);
    }

    let files = Mutex::new(Vec::new());
    let read_errors = Mutex::new(Vec::new());
    let total = AtomicUsize::new(0);
    let searched = AtomicBool::new(false);
    let exceeded = || opts.max_matches > 0 && total.load(Ordering::Relaxed) > opts.max_matches;
    let visit = |path: &Path, shown: Vec<u8>, searcher: &mut Searcher| {
        searched.store(true, Ordering::Relaxed);
        let stamp = stamp(path);
        let limit = if opts.max_matches > 0 { opts.max_matches + 1 } else { 0 };
        let mut found = Collect::new(&matcher, replacement, limit);
        if let Err(e) = searcher.search_path(&matcher, path, &mut found) {
            let shown = String::from_utf8_lossy(&shown);
            read_errors.lock().unwrap().push(format!("rg: {shown}: {e}"));
        } else if !found.binary && !found.blocks.is_empty() {
            total.fetch_add(found.count, Ordering::Relaxed);
            files.lock().unwrap().push(FoundFile {
                path: shown,
                stamp,
                blocks: found.blocks,
            });
        }
        !exceeded()
    };
    let mut errors = walk_files(&flags, opts, cancel, visit, &searcher)?;
    errors.extend(read_errors.into_inner().unwrap());
    if opts.paths.is_empty() && !searched.into_inner() && !cancel.load(Ordering::Relaxed) {
        errors.push(
            "rg: No files were searched, which means ripgrep probably applied a filter you didn't expect.\n\
             Running with --debug will show why files are being skipped."
                .to_string(),
        );
    }
    let mut files = files.into_inner().unwrap();
    files.sort_by(|a, b| a.path.cmp(&b.path));
    // Two of the given paths may hold the same file.
    files.dedup_by(|a, b| a.path == b.path);
    if let Some(time) = flags.sort {
        files.sort_by_cached_key(|f| {
            let path = opts.root.join(Path::new(OsStr::from_bytes(&f.path)));
            fs::metadata(path).and_then(|m| time(&m)).ok()
        });
    }
    if flags.reverse {
        files.reverse();
    }
    Ok(ReplacePreviewResult {
        files,
        total_matches: total.load(Ordering::Relaxed),
        truncated: exceeded(),
        cancelled: cancel.load(Ordering::Relaxed),
        errors,
        message: None,
    })
}

/// Splice `spans` (ascending, not overlapping) into `content`.
fn splice(content: &[u8], spans: &[(usize, usize, Vec<u8>)]) -> Result<Vec<u8>, String> {
    let mut out = Vec::with_capacity(content.len());
    let mut last = 0;
    for (start, end, text) in spans {
        if *start < last || end < start || *end > content.len() {
            return Err("edits do not fit the file".to_string());
        }
        out.extend_from_slice(&content[last..*start]);
        out.extend_from_slice(text);
        last = *end;
    }
    out.extend_from_slice(&content[last..]);
    Ok(out)
}

/// Give a multi-line replacement the line ending of the file it goes into.
fn with_eol(text: Vec<u8>, crlf: bool) -> Vec<u8> {
    if !crlf || !text.contains(&b'\n') {
        return text;
    }
    let mut out = Vec::with_capacity(text.len() + 8);
    for byte in text {
        if byte == b'\n' && out.last() != Some(&b'\r') {
            out.push(b'\r');
        }
        out.push(byte);
    }
    out
}

/// Results do not include the byte order mark, and UTF-16 results are transcoded.
fn bom_length(content: &[u8]) -> Result<usize, String> {
    if content.starts_with(&[0xFF, 0xFE]) || content.starts_with(&[0xFE, 0xFF]) {
        return Err("skipped, UTF-16 is not supported".to_string());
    }
    Ok(if content.starts_with(&[0xEF, 0xBB, 0xBF]) { 3 } else { 0 })
}

fn uses_crlf(content: &[u8]) -> bool {
    content
        .iter()
        .position(|b| *b == b'\n')
        .is_some_and(|at| at > 0 && content[at - 1] == b'\r')
}

const CHANGED: &str = "skipped, it changed since the search";

/// Run `edit` over `items` from a few threads; it returns the number of changes it wrote.
fn write_files<T: Sync>(
    items: &[T],
    cancel: &AtomicBool,
    name: impl Fn(&T) -> String + Sync,
    edit: impl Fn(&T) -> Result<usize, String> + Sync,
) -> ReplaceApplyResult {
    let next = AtomicUsize::new(0);
    let result = Mutex::new(ReplaceApplyResult::default());
    std::thread::scope(|scope| {
        for _ in 0..items.len().min(4) {
            scope.spawn(|| {
                while !cancel.load(Ordering::Relaxed) {
                    let Some(item) = items.get(next.fetch_add(1, Ordering::Relaxed)) else {
                        return;
                    };
                    let outcome = edit(item);
                    let mut result = result.lock().unwrap();
                    match outcome {
                        Ok(0) => {}
                        Ok(count) => {
                            result.files_changed += 1;
                            result.replacements += count;
                        }
                        Err(e) => result.errors.push((name(item), e)),
                    }
                }
            });
        }
    });
    let mut result = result.into_inner().unwrap();
    result.errors.sort();
    result.cancelled = cancel.load(Ordering::Relaxed);
    result
}

/// Replace every match on disk, in the files as they are now.
pub fn apply_replace(opts: &ReplaceOptions, cancel: &AtomicBool) -> Result<ReplaceApplyResult, String> {
    let mut flags = Flags::parse(opts)?;
    with_matcher!(flags, &opts.pattern, |matcher| apply_with(opts, flags, matcher, cancel))
}

fn apply_with<M: GrepMatcher + Sync>(
    opts: &ReplaceOptions,
    mut flags: Flags,
    matcher: M,
    cancel: &AtomicBool,
) -> Result<ReplaceApplyResult, String> {
    (flags.before, flags.after) = (0, 0);
    let searcher = flags.searcher();
    let replacement = flags.replacement.clone().unwrap_or_default();

    // All files first: the walk must not meet the temporary files of the writes.
    let paths = Mutex::new(Vec::new());
    let visit = |path: &Path, shown: Vec<u8>, searcher: &mut Searcher| {
        let mut found = Collect::new(&matcher, None, 1);
        // Files that cannot be read were reported by the search.
        if searcher.search_path(&matcher, path, &mut found).is_ok() && found.count > 0 {
            paths.lock().unwrap().push((path.to_path_buf(), shown));
        }
        true
    };
    walk_files(&flags, opts, cancel, visit, &searcher)?;
    let mut paths = paths.into_inner().unwrap();
    paths.sort();
    paths.dedup();

    let builder = &flags.searcher;
    let edit = |(path, _): &(PathBuf, Vec<u8>)| -> Result<usize, String> {
        let before = stamp(path);
        let content = fs::read(path).map_err(|e| e.to_string())?;
        let bom = bom_length(&content)?;
        let crlf = uses_crlf(&content);
        let mut found = Collect::new(&matcher, Some(replacement.as_bytes()), 0);
        builder
            .build()
            .search_slice(&matcher, &content[bom..], &mut found)
            .map_err(|e| e.to_string())?;
        if found.binary {
            return Ok(0);
        }
        let mut spans = Vec::with_capacity(found.count);
        for block in found.blocks {
            let base = block.offset as usize + bom;
            for span in block.spans.unwrap_or_default() {
                let text = with_eol(span.replacement.unwrap_or_default(), crlf);
                spans.push((base + span.start, base + span.end, text));
            }
        }
        let updated = splice(&content, &spans)?;
        if updated == content {
            return Ok(0);
        }
        if stamp(path) != before {
            return Err(CHANGED.to_string());
        }
        overwrite(path, &updated)?;
        Ok(spans.len())
    };
    Ok(write_files(
        &paths,
        cancel,
        |(_, shown)| String::from_utf8_lossy(shown).into_owned(),
        edit,
    ))
}

/// Write edited result lines, or replacements computed by the caller, back to their files.
pub fn apply_edits(root: &Path, files: &[FileEdits], cancel: &AtomicBool) -> ReplaceApplyResult {
    let edit = |file: &FileEdits| -> Result<usize, String> {
        let path = root.join(&file.path);
        let before = stamp(&path);
        if file.stamp.as_ref().is_some_and(|seen| *seen != before) {
            return Err(CHANGED.to_string());
        }
        let content = fs::read(&path).map_err(|e| e.to_string())?;
        let bom = bom_length(&content)?;
        let crlf = uses_crlf(&content);
        let mut spans: Vec<_> = file
            .spans
            .iter()
            .map(|(start, end, text)| (bom + start, bom + end, with_eol(text.clone(), crlf)))
            .collect();
        if !file.lines.is_empty() {
            let mut starts = vec![bom];
            starts.extend(content.iter().enumerate().filter(|(_, b)| **b == b'\n').map(|(i, _)| i + 1));
            for (line, old, new) in &file.lines {
                let changed = || format!("line {line} {CHANGED}");
                let from = *line.checked_sub(1).and_then(|i| starts.get(i)).ok_or_else(changed)?;
                let end = starts.get(*line).map_or(content.len(), |next| next - 1);
                let mut current = &content[from..end];
                current = current.strip_suffix(b"\r").unwrap_or(current);
                if current != old.as_slice() {
                    return Err(changed());
                }
                spans.push((from, from + current.len(), new.clone()));
            }
            spans.sort();
        }
        let updated = splice(&content, &spans)?;
        if updated == content {
            return Ok(0);
        }
        if stamp(&path) != before {
            return Err(CHANGED.to_string());
        }
        overwrite(&path, &updated)?;
        Ok(spans.len())
    };
    write_files(files, cancel, |file| file.path.display().to_string(), edit)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::{TempDir, tempdir};

    static LIVE: AtomicBool = AtomicBool::new(false);

    fn project(files: &[(&str, &[u8])]) -> TempDir {
        let dir = tempdir().unwrap();
        for (name, content) in files {
            let path = dir.path().join(name);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, content).unwrap();
        }
        dir
    }

    fn options(dir: &TempDir, pattern: &str, replacement: &str, flags: &str) -> ReplaceOptions {
        ReplaceOptions {
            root: dir.path().to_path_buf(),
            pattern: pattern.to_string(),
            replacement: Some(replacement.to_string()),
            flags: flags.split_whitespace().map(str::to_string).collect(),
            ..Default::default()
        }
    }

    fn shown(result: &ReplacePreviewResult) -> Vec<String> {
        let name = |f: &FoundFile| String::from_utf8(f.path.clone()).unwrap();
        result.files.iter().map(name).collect()
    }

    fn read(dir: &TempDir, name: &str) -> Vec<u8> {
        fs::read(dir.path().join(name)).unwrap()
    }

    #[test]
    fn preview_and_apply_agree() {
        let dir = project(&[
            ("a.lua", b"local foo_1 = 1\nlocal foo_2 = foo_3\n"),
            ("b.txt", b"local foo_9 = 9\n"),
            ("bin.lua", b"\x00foo_3\x00"),
            (".hidden.lua", b"foo_4\n"),
        ]);
        let mut opts = options(&dir, "foo_(?P<n>[0-9]+)", "bar_${n}$$", "");
        opts.globs = vec!["*.lua".to_string()];
        let preview = preview_replace(&opts, &LIVE).unwrap();
        // A glob brings hidden files back, as in ripgrep.
        assert_eq!(shown(&preview), [".hidden.lua", "a.lua"]);
        assert_eq!(preview.total_matches, 4);
        let second = &preview.files[1].blocks[1];
        assert_eq!((second.line, second.offset), (2, 16));
        let spans = second.spans.as_ref().unwrap();
        assert_eq!((spans[1].start, spans[1].end), (14, 19));
        assert_eq!(spans[1].replacement.as_deref(), Some(&b"bar_3$"[..]));

        let applied = apply_replace(&opts, &LIVE).unwrap();
        assert_eq!((applied.files_changed, applied.replacements), (2, 4));
        assert!(applied.errors.is_empty());
        assert_eq!(read(&dir, "a.lua"), b"local bar_1$ = 1\nlocal bar_2$ = bar_3$\n");
        assert_eq!(read(&dir, "b.txt"), b"local foo_9 = 9\n");
    }

    #[test]
    fn flags_follow_ripgrep() {
        let dir = project(&[
            ("a.rs", b"one\nFoo.x\ntwo\nfoo_x\n"),
            (".h/b.rs", b"foo.x\n"),
            ("c.py", b"foo.x\n"),
        ]);
        let run = |pattern: &str, flags: &str| preview_replace(&options(&dir, pattern, "", flags), &LIVE);
        assert_eq!(run("foo.x", "").unwrap().total_matches, 2);
        assert_eq!(run("foo.x", "-iF").unwrap().total_matches, 2);
        assert_eq!(shown(&run("foo.x", "-F --hidden").unwrap()), [".h/b.rs", "c.py"]);
        assert_eq!(shown(&run("foo.x", "-t rust").unwrap()), ["a.rs"]);
        assert_eq!(shown(&run("foo.x", "-g!*.py").unwrap()), ["a.rs"]);
        assert_eq!(run("foo", "-w").unwrap().total_matches, 1);
        assert!(run("foo", "-g*.none").unwrap().errors[0].contains("No files were searched"));
        let context = run("two", "-C1").unwrap();
        let lines: Vec<_> = context.files[0].blocks.iter().map(|b| (b.line, b.spans.is_some())).collect();
        assert_eq!(lines, [(2, false), (3, true), (4, false)]);
        assert_eq!(run("x", "--nope").unwrap_err(), "rg: unrecognized flag --nope");
        assert!(run("(", "").unwrap_err().contains("unclosed group"));
        assert!(run("a\nb", "").unwrap_err().contains("--multiline"));
        assert!(run("x", "--help").unwrap().message.is_some());
        assert_eq!(shown(&run("x", "--sortr=path").unwrap()), ["c.py", "a.rs"]);
        fs::write(dir.path().join("skip"), "*.py\n").unwrap();
        assert_eq!(shown(&run("foo.x", "--ignore-file=skip -i").unwrap()), ["a.rs"]);
        let mut opts = options(&dir, "foo", "", "");
        opts.paths = vec!["c.py".to_string(), ".h".to_string(), "gone".to_string()];
        let result = preview_replace(&opts, &LIVE).unwrap();
        assert_eq!(shown(&result), [".h/b.rs", "c.py"]);
        assert_eq!(result.errors.len(), 1);
    }

    #[test]
    fn bytes_around_a_match_survive() {
        let dir = project(&[
            ("crlf.txt", b"a\r\nfoo\r\nb\r\n"),
            ("latin1.txt", b"caf\xe9 foo\n"),
            ("bom.txt", b"\xef\xbb\xbffoo\nno newline foo"),
            ("utf16.txt", b"\xff\xfef\0o\0o\0\n\0"),
        ]);
        let applied = apply_replace(&options(&dir, "^foo|foo", "x\ny", ""), &LIVE).unwrap();
        assert_eq!(read(&dir, "crlf.txt"), b"a\r\nx\r\ny\r\nb\r\n");
        assert_eq!(read(&dir, "latin1.txt"), b"caf\xe9 x\ny\n");
        assert_eq!(read(&dir, "bom.txt"), b"\xef\xbb\xbfx\ny\nno newline x\ny");
        assert_eq!(read(&dir, "utf16.txt"), b"\xff\xfef\0o\0o\0\n\0");
        assert_eq!(applied.errors, [("utf16.txt".to_string(), "skipped, UTF-16 is not supported".to_string())]);

        let preview = preview_replace(&options(&dir, "newline", "N", ""), &LIVE).unwrap();
        let (file, block) = (&preview.files[0], &preview.files[0].blocks[0]);
        let span = &block.spans.as_ref().unwrap()[0];
        let at = block.offset as usize;
        let edit = FileEdits {
            path: "bom.txt".into(),
            stamp: Some(file.stamp.clone()),
            spans: vec![(at + span.start, at + span.end, b"N".to_vec())],
            lines: vec![(1, b"x".to_vec(), b"X".to_vec())],
        };
        assert!(apply_edits(dir.path(), &[edit], &LIVE).errors.is_empty());
        assert_eq!(read(&dir, "bom.txt"), b"\xef\xbb\xbfX\ny\nno N x\ny");
    }

    #[test]
    fn multiline_and_empty_matches() {
        let dir = project(&[("a.txt", b"foo\nbar\nbaz\n")]);
        let preview = preview_replace(&options(&dir, "o\nb", "_", "-U"), &LIVE).unwrap();
        assert_eq!(preview.files[0].blocks[0].text, b"foo\nbar");
        apply_replace(&options(&dir, "o\nb", "_", "-U"), &LIVE).unwrap();
        assert_eq!(read(&dir, "a.txt"), b"fo_ar\nbaz\n");
        let applied = apply_replace(&options(&dir, "^", "> ", ""), &LIVE).unwrap();
        assert_eq!(applied.replacements, 2);
        assert_eq!(read(&dir, "a.txt"), b"> fo_ar\n> baz\n");
    }

    #[test]
    fn limits_and_text() {
        let dir = project(&[("a.txt", "xé foo foo\n".repeat(50).as_bytes())]);
        let mut opts = options(&dir, "foo", "", "");
        opts.max_matches = 10;
        let preview = preview_replace(&opts, &LIVE).unwrap();
        assert!(preview.truncated && preview.total_matches < 20);
        opts.text = Some(b"foo".to_vec());
        assert_eq!(preview_replace(&opts, &LIVE).unwrap().total_matches, 1);
    }

    #[test]
    fn pcre2_engine() {
        let dir = project(&[("a.txt", b"foobar foobaz\nFOObaz foofoo\n")]);
        let run = |pattern: &str, flags: &str| preview_replace(&options(&dir, pattern, "[$1]", flags), &LIVE);
        assert!(run("foo(?=baz)", "").unwrap_err().contains("with the --pcre2 flag"));
        assert!(run("foo(?=baz", "--engine=auto").unwrap_err().contains("PCRE2 regex engine error"));
        assert_eq!(run("foo(?=baz)", "-P").unwrap().total_matches, 1);
        assert_eq!(run("foo(?=baz)", "-iP").unwrap().total_matches, 2);
        assert_eq!(run("foo(?=baz)", "--engine auto").unwrap().total_matches, 1);
        assert_eq!(run(r"baz\nFOO", "-PU").unwrap().total_matches, 1);
        let applied = apply_replace(&options(&dir, r"(foo)\1|(?<=foo)bar", "<$1>", "-P"), &LIVE).unwrap();
        assert_eq!(applied.replacements, 2);
        assert_eq!(read(&dir, "a.txt"), b"foo<> foobaz\nFOObaz <foo>\n");
    }

    #[test]
    fn edits_check_the_old_text() {
        let dir = project(&[("a.txt", b"one\r\ntwo\r\nthree"), ("b.txt", b"abcdef")]);
        let line = |n: usize, old: &str, new: &str| (n, old.as_bytes().to_vec(), new.as_bytes().to_vec());
        let edits = |path: &str| FileEdits { path: path.into(), ..Default::default() };
        let apply = |file: FileEdits| apply_edits(dir.path(), &[file], &LIVE);

        let lines = vec![line(3, "three", "3"), line(1, "one", "")];
        assert_eq!(apply(FileEdits { lines, ..edits("a.txt") }).replacements, 2);
        assert_eq!(read(&dir, "a.txt"), b"\r\ntwo\r\n3");
        let lines = vec![line(2, "two", "2"), line(3, "three", "x")];
        assert_eq!(apply(FileEdits { lines, ..edits("a.txt") }).errors.len(), 1);
        let lines = vec![line(9, "", "x")];
        assert_eq!(apply(FileEdits { lines, ..edits("a.txt") }).errors.len(), 1);
        assert_eq!(read(&dir, "a.txt"), b"\r\ntwo\r\n3");

        let spans = vec![(1, 2, b"_".to_vec()), (4, 6, Vec::new())];
        assert_eq!(apply(FileEdits { spans, ..edits("b.txt") }).files_changed, 1);
        assert_eq!(read(&dir, "b.txt"), b"a_cd");
        let stale = FileEdits { stamp: Some("1:1".into()), spans: vec![(0, 1, Vec::new())], ..edits("b.txt") };
        assert_eq!(apply(stale).errors.len(), 1);
    }
}
