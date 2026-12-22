//! Picker corpus: streaming file/grep producers plus the matcher that ranks them.
//!
//! The matcher and its scoring are derived from snacks.nvim (Apache-2.0, Folke Lemaitre),
//! `picker/core/matcher.lua` and `picker/core/score.lua`, itself a port of fzf's algo.go.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::Instant;

use grep_matcher::Matcher as _;
use grep_regex::{RegexMatcher, RegexMatcherBuilder};
use grep_searcher::sinks::Bytes;
use grep_searcher::{BinaryDetection, SearcherBuilder};
use ignore::overrides::OverrideBuilder;
use ignore::types::TypesBuilder;
use ignore::{WalkBuilder, WalkState};

const DEFAULT_SCORE: f32 = 1000.0;
const INVERSE_SCORE: f32 = 1000.0;
const PARALLEL_FROM: usize = 20_000;
const MAX_COLUMNS: usize = 500;

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd)]
enum Class {
    White,
    NonWord,
    Delimiter,
    Lower,
    Upper,
    Number,
}

fn class(b: u8) -> Class {
    match b {
        b' ' | b'\t'..=b'\r' => Class::White,
        b'/' | b'\\' | b',' | b':' | b';' | b'|' => Class::Delimiter,
        b'0'..=b'9' => Class::Number,
        b'A'..=b'Z' => Class::Upper,
        b'a'..=b'z' => Class::Lower,
        _ => Class::NonWord,
    }
}

fn bonus(prev: Class, cur: Class) -> i32 {
    if cur > Class::NonWord {
        match prev {
            Class::White => return 10,
            Class::Delimiter => return 9,
            Class::NonWord => return 8,
            _ => {}
        }
    }
    if (prev == Class::Lower && cur == Class::Upper)
        || (prev != Class::Number && cur == Class::Number)
    {
        return 7;
    }
    match cur {
        Class::NonWord | Class::Delimiter => 8,
        Class::White => 10,
        _ => 0,
    }
}

struct Score<'a> {
    text: &'a [u8],
    score: i32,
    consecutive: u32,
    prev_class: Class,
    prev: Option<usize>,
    first_bonus: i32,
}

impl<'a> Score<'a> {
    fn new(text: &'a [u8], first: usize, is_file: bool) -> Self {
        let mut s = Score {
            text,
            score: 0,
            consecutive: 0,
            prev_class: if first > 0 { class(text[first - 1]) } else { Class::White },
            prev: None,
            first_bonus: 0,
        };
        if is_file && !text[(first + 1).min(text.len())..].contains(&b'/') {
            s.score += 6;
        }
        s.update(first);
        s
    }

    fn update(&mut self, pos: usize) {
        let cur = class(self.text[pos]);
        let gap = self.prev.map_or(0, |p| pos - p - 1);
        let mut b;
        if gap > 0 {
            b = bonus(class(self.text[pos - 1]), cur);
            self.score -= 3 + (gap as i32 - 1);
            self.consecutive = 0;
            self.first_bonus = 0;
        } else {
            b = bonus(self.prev_class, cur);
            if self.consecutive == 0 {
                self.first_bonus = b;
            } else {
                if b >= 8 && b > self.first_bonus {
                    self.first_bonus = b;
                }
                b = b.max(self.first_bonus).max(4);
            }
            self.consecutive += 1;
        }
        if self.prev.is_none() {
            b *= 2;
        }
        self.score += 16 + b;
        self.prev_class = cur;
        self.prev = Some(pos);
    }
}

#[derive(Debug, Default, Clone)]
struct Term {
    pattern: Vec<u8>,
    field: Option<String>,
    entropy: i32,
    ignorecase: bool,
    fuzzy: bool,
    inverse: bool,
    word: bool,
    prefix: bool,
    suffix: bool,
}

/// A parsed search pattern: AND of ORs, with snacks' field, exact, prefix, suffix and inverse terms.
#[derive(Debug, Default, Clone)]
pub struct Pattern {
    terms: Vec<Vec<Term>>,
    /// `file:line:col` typed in the pattern.
    pub pos: Option<(u32, u32)>,
}

fn strip_number(s: &str) -> Option<(&str, Option<u32>)> {
    let (head, tail) = s.rsplit_once(':')?;
    tail.bytes().all(|b| b.is_ascii_digit()).then(|| (head, tail.parse().ok()))
}

fn looks_like_file(s: &str) -> bool {
    s.contains(['/', '\\'])
        || s.rsplit_once('.').is_some_and(|(stem, ext)| {
            !stem.is_empty()
                && !ext.is_empty()
                && ext.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
        })
}

fn file_pos(s: &str) -> Option<(&str, (u32, u32))> {
    let (one, last) = strip_number(s)?;
    if let Some((two, first)) = strip_number(one)
        && looks_like_file(two)
    {
        return Some((two, (first.unwrap_or(1), last.unwrap_or(0))));
    }
    looks_like_file(one).then(|| (one, (last.unwrap_or(1), 0)))
}

impl Pattern {
    pub fn parse(input: &str) -> Self {
        let mut out = Pattern::default();
        let mut is_or = false;
        for raw in input.trim().split(' ').filter(|p| !p.is_empty()) {
            if raw == "|" {
                is_or = true;
                continue;
            }
            let term = out.term(raw);
            if !term.pattern.is_empty() {
                match out.terms.last_mut() {
                    Some(last) if is_or => last.push(term),
                    _ => out.terms.push(vec![term]),
                }
            }
            is_or = false;
        }
        for any in &mut out.terms {
            any.sort_by_key(|t| t.entropy);
        }
        out.terms.sort_by_key(|any| std::cmp::Reverse(any[0].entropy));
        out
    }

    fn term(&mut self, raw: &str) -> Term {
        let mut t = Term { fuzzy: true, ..Term::default() };
        let mut owned;
        let mut p = raw;
        if let Some((file, pos)) = file_pos(p) {
            t.field = Some("file".into());
            owned = file.to_string();
            owned.push('$');
            p = &owned;
            self.pos = Some(pos);
        }
        if let Some((field, rest)) = raw.split_once(':')
            && field.len() >= 2
            && field.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
        {
            t.field = Some(field.to_string());
            p = rest;
        }
        t.ignorecase = !p.bytes().any(|b| b.is_ascii_uppercase());
        let lower = t.ignorecase;
        if let Some(rest) = p.strip_prefix('!') {
            (t.fuzzy, t.inverse, p) = (false, true, rest);
            t.entropy -= 1;
        }
        if let Some(rest) = p.strip_prefix('\'') {
            (t.fuzzy, p) = (false, rest);
            t.entropy += 10;
            if let Some(rest) = p.strip_suffix('\'') {
                (t.word, p) = (true, rest);
                t.entropy += 10;
            }
        } else if let Some(rest) = p.strip_prefix('^') {
            (t.fuzzy, t.prefix, p) = (false, true, rest);
            t.entropy += 20;
        }
        if let Some(rest) = p.strip_suffix('$') {
            (t.fuzzy, t.suffix, p) = (false, true, rest);
            t.entropy += 20;
        }
        let rare = p.bytes().filter(|b| !b.is_ascii_alphanumeric()).count();
        t.entropy += p.len().min(20) as i32 + rare as i32 * 2;
        if !lower {
            t.entropy *= 2;
        }
        t.pattern = p.as_bytes().to_vec();
        t
    }

    pub fn is_empty(&self) -> bool {
        self.terms.is_empty()
    }

    /// Fields other than `text` used by the pattern.
    pub fn fields(&self) -> Vec<String> {
        let mut out: Vec<String> =
            self.terms.iter().flatten().filter_map(|t| t.field.clone()).collect();
        out.sort();
        out.dedup();
        out
    }

    fn score<'a>(&self, is_file: bool, field: impl Fn(Option<&str>) -> Option<&'a [u8]>) -> f32 {
        if self.terms.is_empty() {
            return DEFAULT_SCORE;
        }
        let mut total = 0.0;
        for any in &self.terms {
            let hit = any.iter().find_map(|t| t.run(field(t.field.as_deref()), is_file));
            match hit {
                Some((score, _, _)) => total += score,
                None => return 0.0,
            }
        }
        total
    }

    /// 0-based byte offsets matched in `text` for the terms that apply to `field` (`None` = text).
    pub fn positions(&self, text: &[u8], field: Option<&str>, is_file: bool) -> Vec<u32> {
        let mut out = Vec::new();
        for t in self.terms.iter().flatten().filter(|t| t.field.as_deref() == field && !t.inverse) {
            let Some((_, from, to)) = t.run(Some(text), is_file) else { continue };
            if t.fuzzy {
                let mut at = from;
                out.push(at as u32);
                for &c in &t.pattern[1..] {
                    let Some(next) = find_byte(text, c, at + 1, t.ignorecase) else { break };
                    at = next;
                    out.push(at as u32);
                }
            } else {
                out.extend(from as u32..to as u32);
            }
        }
        out.sort_unstable();
        out.dedup();
        out
    }
}

fn eq(a: u8, b: u8, ignorecase: bool) -> bool {
    a == b || (ignorecase && a.to_ascii_lowercase() == b)
}

fn find_byte(text: &[u8], c: u8, from: usize, ignorecase: bool) -> Option<usize> {
    text.get(from..)?.iter().position(|&b| eq(b, c, ignorecase)).map(|i| i + from)
}

fn slice_eq(text: &[u8], pat: &[u8], ignorecase: bool) -> bool {
    text.len() == pat.len() && text.iter().zip(pat).all(|(&a, &b)| eq(a, b, ignorecase))
}

impl Term {
    /// Score and half-open byte range of the best match.
    fn run(&self, text: Option<&[u8]>, is_file: bool) -> Option<(f32, usize, usize)> {
        let Some(text) = text else {
            return self.inverse.then_some((INVERSE_SCORE, 0, 0));
        };
        if self.fuzzy {
            return self.fuzzy(text, is_file);
        }
        let n = self.pattern.len();
        let found = if self.prefix {
            (text.len() >= n && slice_eq(&text[..n], &self.pattern, self.ignorecase)).then_some(0)
        } else if self.suffix {
            let at = text.len().checked_sub(n);
            at.filter(|&at| slice_eq(&text[at..], &self.pattern, self.ignorecase))
        } else {
            (0..(text.len() + 1).saturating_sub(n)).find(|&at| {
                slice_eq(&text[at..at + n], &self.pattern, self.ignorecase)
                    && (!self.word
                        || ((at == 0 || class(text[at - 1]) < Class::Lower)
                            && (at + n == text.len() || class(text[at + n]) < Class::Lower)))
            })
        };
        if self.inverse {
            return found.is_none().then_some((INVERSE_SCORE, 0, 0));
        }
        let at = found?;
        let mut s = Score::new(text, at, is_file);
        for i in at + 1..at + n {
            s.update(i);
        }
        Some((s.score as f32, at, at + n))
    }

    fn fuzzy_from(&self, text: &[u8], init: usize, is_file: bool) -> Option<(i32, usize, usize)> {
        let from = find_byte(text, self.pattern[0], init, self.ignorecase)?;
        // Find the whole subsequence before paying for the score.
        let mut last = from;
        for &c in &self.pattern[1..] {
            last = find_byte(text, c, last + 1, self.ignorecase)?;
        }
        let mut s = Score::new(text, from, is_file);
        let mut at = from;
        for &c in &self.pattern[1..] {
            at = find_byte(text, c, at + 1, self.ignorecase)?;
            s.update(at);
        }
        Some((s.score, from, last + 1))
    }

    fn fuzzy(&self, text: &[u8], is_file: bool) -> Option<(f32, usize, usize)> {
        let mut best = self.fuzzy_from(text, 0, is_file)?;
        let mut from = best.1;
        while let Some(next) = self.fuzzy_from(text, from + 1, is_file) {
            if next.0 > best.0 {
                best = next;
            }
            from = next.1;
        }
        Some((best.0 as f32, best.1, best.2))
    }
}

/// One candidate. `file_len > 0` marks the path prefix of producer-made (files/grep) entries.
#[derive(Debug, Clone)]
pub struct Entry {
    pub text: Box<[u8]>,
    pub file_len: u32,
    pub line: u32,
    /// 1-based byte column of the first match.
    pub col: u32,
    pub end_col: u32,
    pub score_add: f32,
    pub is_file: bool,
}

impl Entry {
    pub fn new(text: Vec<u8>, is_file: bool, score_add: f32) -> Self {
        Entry {
            text: text.into_boxed_slice(),
            file_len: 0,
            line: 0,
            col: 0,
            end_col: 0,
            score_add,
            is_file,
        }
    }

    pub fn file(text: Vec<u8>) -> Self {
        let file_len = text.len() as u32;
        Entry { file_len, ..Entry::new(text, true, 0.0) }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Sort {
    /// Score, then shorter text, then insertion order.
    ScoreLen,
    /// Score, then insertion order.
    Score,
    /// Insertion order.
    Index,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MatchOptions {
    pub pattern: String,
    pub sort: Sort,
    /// Rank even with an empty pattern (frecency-only ordering).
    pub sort_empty: bool,
}

type Hit = (f32, u32, u32);

#[derive(Default)]
struct MatchState {
    opts: Option<MatchOptions>,
    pattern: Pattern,
    upto: usize,
    hits: Vec<Hit>,
}

/// Entries in shared chunks, so a matcher works on a cheap snapshot and never blocks the UI.
#[derive(Default, Clone)]
struct Entries {
    chunks: Vec<(usize, Arc<Vec<Entry>>)>,
    len: usize,
}

impl Entries {
    fn extend(&mut self, items: Vec<Entry>) {
        let n = items.len();
        let open = self.chunks.last_mut().and_then(|(_, last)| Arc::get_mut(last));
        match open.filter(|last| last.len() < 4096) {
            Some(last) => last.extend(items),
            None => self.chunks.push((self.len, Arc::new(items))),
        }
        self.len += n;
    }

    fn get(&self, index: usize) -> Option<&Entry> {
        let chunk = self.chunks.partition_point(|c| c.0 <= index).checked_sub(1)?;
        let (start, items) = &self.chunks[chunk];
        items.get(index - start)
    }

    fn range(&self, range: std::ops::Range<usize>) -> impl Iterator<Item = (usize, &Entry)> {
        let first = self.chunks.partition_point(|c| c.0 <= range.start).saturating_sub(1);
        let start = range.start;
        self.chunks[first..]
            .iter()
            .flat_map(|(at, items)| items.iter().enumerate().map(move |(i, e)| (at + i, e)))
            .skip_while(move |(i, _)| *i < start)
            .take_while(move |(i, _)| *i < range.end)
    }
}

/// Candidates shared between producers, matcher jobs and the UI.
#[derive(Default)]
pub struct Corpus {
    entries: RwLock<Entries>,
    fields: RwLock<HashMap<String, Vec<Option<Vec<u8>>>>>,
    state: Mutex<MatchState>,
    /// Entry indices in rank order; `None` means every entry in insertion order.
    published: RwLock<Option<Vec<u32>>>,
}

impl Corpus {
    pub fn extend(&self, items: Vec<Entry>) -> usize {
        let mut entries = self.entries.write().unwrap();
        if !items.is_empty() {
            entries.extend(items);
        }
        entries.len
    }

    pub fn set_field(&self, name: String, values: Vec<Option<Vec<u8>>>) {
        self.fields.write().unwrap().insert(name, values);
        self.state.lock().unwrap().opts = None;
    }

    pub fn len(&self) -> usize {
        self.entries.read().unwrap().len
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    pub fn get(&self, index: usize) -> Option<Entry> {
        self.entries.read().unwrap().get(index).cloned()
    }

    pub fn count(&self) -> usize {
        match &*self.published.read().unwrap() {
            Some(hits) => hits.len(),
            None => self.len(),
        }
    }

    /// Entry index shown at `rank` (both 0-based).
    pub fn at(&self, rank: usize) -> Option<usize> {
        match &*self.published.read().unwrap() {
            Some(hits) => hits.get(rank).map(|&i| i as usize),
            None => (rank < self.len()).then_some(rank),
        }
    }

    /// (Re)rank the corpus, reusing previous hits when only new entries arrived.
    /// Returns false when cancelled, leaving the published ranking untouched.
    pub fn run_match(&self, opts: &MatchOptions, cancel: &AtomicBool) -> bool {
        let mut state = self.state.lock().unwrap();
        if cancel.load(Ordering::Relaxed) {
            return false;
        }
        if state.opts.as_ref() != Some(opts) {
            *state = MatchState {
                pattern: Pattern::parse(&opts.pattern),
                opts: Some(opts.clone()),
                ..MatchState::default()
            };
        }
        if state.pattern.is_empty() && !(opts.sort_empty && opts.sort != Sort::Index) {
            *self.published.write().unwrap() = None;
            return true;
        }

        let entries = self.entries.read().unwrap().clone();
        let fields = self.fields.read().unwrap();
        let from = state.upto;
        let scan = |range: std::ops::Range<usize>| {
            let mut out: Vec<Hit> = Vec::new();
            for (i, e) in entries.range(range) {
                if i % 4096 == 0 && cancel.load(Ordering::Relaxed) {
                    break;
                }
                let score = state.pattern.score(e.is_file, |field| match field {
                    None => Some(&e.text[..]),
                    Some(name) => match fields.get(name) {
                        Some(col) => col.get(i).and_then(|v| v.as_deref()),
                        None if e.file_len > 0 && name == "file" => {
                            Some(&e.text[..e.file_len as usize])
                        }
                        None => None,
                    },
                });
                if score != 0.0 {
                    out.push((score + e.score_add, e.text.len() as u32, i as u32));
                }
            }
            out
        };
        let todo = entries.len - from;
        let mut fresh = if todo > PARALLEL_FROM {
            let threads = std::thread::available_parallelism().map_or(4, |n| n.get().min(8));
            let step = todo.div_ceil(threads);
            std::thread::scope(|s| {
                let scan = &scan;
                let handles: Vec<_> = (0..threads)
                    .map(|t| {
                        let start = (from + t * step).min(entries.len);
                        let end = (start + step).min(entries.len);
                        s.spawn(move || scan(start..end))
                    })
                    .collect();
                handles.into_iter().flat_map(|h| h.join().unwrap_or_default()).collect()
            })
        } else {
            scan(from..entries.len)
        };
        if cancel.load(Ordering::Relaxed) {
            return false;
        }
        state.upto = entries.len;
        state.hits.append(&mut fresh);
        match opts.sort {
            Sort::Index => {}
            Sort::Score => state.hits.sort_by(|a, b| b.0.total_cmp(&a.0).then(a.2.cmp(&b.2))),
            Sort::ScoreLen => state
                .hits
                .sort_by(|a, b| b.0.total_cmp(&a.0).then(a.1.cmp(&b.1)).then(a.2.cmp(&b.2))),
        }

        *self.published.write().unwrap() = Some(state.hits.iter().map(|h| h.2).collect());
        true
    }
}

/// Options shared by the file walker and grep; field names follow the `rg`/`fd` flags.
#[derive(Debug, Clone, Default)]
pub struct WalkOptions {
    pub cwd: PathBuf,
    /// Search these paths instead of `cwd`; results are then absolute.
    pub paths: Vec<PathBuf>,
    pub hidden: bool,
    pub ignored: bool,
    pub follow: bool,
    /// Gitignore-style globs, `!` excludes.
    pub globs: Vec<String>,
    /// ripgrep file types, `!` excludes.
    pub types: Vec<String>,
    /// Regex for grep, or a file name regex for the walker.
    pub pattern: String,
    pub fixed: bool,
    pub word: bool,
    pub case_sensitive: Option<bool>,
    pub symlinks: bool,
    /// 0 = unlimited.
    pub limit: usize,
}

impl WalkOptions {
    fn walker(&self) -> Result<WalkBuilder, String> {
        let mut roots = self.paths.iter();
        let first = roots.next().unwrap_or(&self.cwd);
        if !first.exists() {
            return Err(format!("path does not exist: {}", first.display()));
        }
        let mut walk = WalkBuilder::new(first);
        for root in roots {
            walk.add(root);
        }
        // Overrides win over ignore rules, so VCS metadata is filtered by name instead.
        let globs = {
            let mut b = OverrideBuilder::new(&self.cwd);
            for g in &self.globs {
                b.add(g).map_err(|e| format!("invalid glob: {e}"))?;
            }
            b.build().map_err(|e| format!("invalid glob: {e}"))?
        };
        if !self.types.is_empty() {
            let mut b = TypesBuilder::new();
            b.add_defaults();
            for t in &self.types {
                match t.strip_prefix('!') {
                    Some(t) => b.negate(t),
                    None => b.select(t),
                };
            }
            walk.types(b.build().map_err(|e| format!("invalid type: {e}"))?);
        }
        walk.hidden(!self.hidden)
            .ignore(!self.ignored)
            .git_ignore(!self.ignored)
            .git_global(!self.ignored)
            .git_exclude(!self.ignored)
            .parents(!self.ignored)
            .follow_links(self.follow)
            .overrides(globs)
            .threads(std::thread::available_parallelism().map_or(4, |n| n.get().min(8)))
            .filter_entry(|e| e.depth() == 0 || (e.file_name() != ".git" && e.file_name() != ".bare"));
        Ok(walk)
    }

    fn matcher(&self) -> Result<RegexMatcher, String> {
        let mut b = RegexMatcherBuilder::new();
        match self.case_sensitive {
            Some(sensitive) => b.case_insensitive(!sensitive),
            None => b.case_smart(true),
        };
        b.fixed_strings(self.fixed)
            .word(self.word)
            .line_terminator(Some(b'\n'))
            .build(&self.pattern)
            .map_err(|e| format!("invalid regex: {e}"))
    }

    fn display(&self, path: &Path) -> Vec<u8> {
        let shown = if self.paths.is_empty() {
            path.strip_prefix(&self.cwd).unwrap_or(path)
        } else {
            path
        };
        shown.as_os_str().as_encoded_bytes().to_vec()
    }
}

/// Appends to the corpus and calls `notify` at most every 40 ms.
struct Feed<'a> {
    corpus: &'a Corpus,
    notify: &'a (dyn Fn() + Sync),
    start: Instant,
    last: AtomicU64,
    pushed: AtomicUsize,
    limit: usize,
    /// Like `fd`, short listings are held back to be sorted; long ones stream.
    held: Mutex<Option<Vec<Entry>>>,
}

impl Feed<'_> {
    /// Returns false once the limit is reached.
    fn push(&self, mut items: Vec<Entry>) -> bool {
        if items.is_empty() {
            return true;
        }
        let mut held = self.held.lock().unwrap();
        if let Some(buffer) = held.as_mut() {
            buffer.append(&mut items);
            if buffer.len() < 1000 && self.start.elapsed().as_millis() < 100 {
                return true;
            }
            items = held.take().unwrap_or_default();
        }
        drop(held);
        let before = self.pushed.fetch_add(items.len(), Ordering::Relaxed);
        if self.limit > 0 {
            items.truncate(self.limit.saturating_sub(before));
        }
        self.corpus.extend(items);
        let now = self.start.elapsed().as_millis() as u64 + 40;
        let last = self.last.load(Ordering::Relaxed);
        if now >= last + 40
            && self.last.compare_exchange(last, now, Ordering::Relaxed, Ordering::Relaxed).is_ok()
        {
            (self.notify)();
        }
        self.limit == 0 || self.pushed.load(Ordering::Relaxed) < self.limit
    }
}

/// Buffers a walker thread's paths and flushes the rest when the thread ends.
struct Batch<'a> {
    feed: &'a Feed<'a>,
    items: Vec<Entry>,
}

impl Drop for Batch<'_> {
    fn drop(&mut self) {
        self.feed.push(std::mem::take(&mut self.items));
    }
}

fn feed<'a>(corpus: &'a Corpus, notify: &'a (dyn Fn() + Sync), limit: usize) -> Feed<'a> {
    Feed {
        corpus,
        notify,
        start: Instant::now(),
        last: AtomicU64::new(0),
        pushed: AtomicUsize::new(0),
        limit,
        held: Mutex::new(None),
    }
}

/// Stream file paths into `corpus` the way `fd --type f --type l` lists them.
pub fn stream_files(
    opts: &WalkOptions,
    corpus: &Corpus,
    cancel: &AtomicBool,
    notify: &(dyn Fn() + Sync),
) -> Result<(), String> {
    let name = if opts.pattern.is_empty() { None } else { Some(opts.matcher()?) };
    let feed = feed(corpus, notify, opts.limit);
    *feed.held.lock().unwrap() = Some(Vec::new());
    opts.walker()?.build_parallel().run(|| {
        let mut batch = Batch { feed: &feed, items: Vec::new() };
        let name = name.clone();
        Box::new(move |entry| {
            if cancel.load(Ordering::Relaxed) {
                return WalkState::Quit;
            }
            let Ok(entry) = entry else { return WalkState::Continue };
            let keep = entry
                .file_type()
                .is_some_and(|t| t.is_file() || (opts.symlinks && t.is_symlink()));
            if !keep
                || name.as_ref().is_some_and(|m| {
                    !m.is_match(entry.file_name().as_encoded_bytes()).unwrap_or(false)
                })
            {
                return WalkState::Continue;
            }
            batch.items.push(Entry::file(opts.display(entry.path())));
            if batch.items.len() >= 256 && !feed_batch(&mut batch) {
                return WalkState::Quit;
            }
            WalkState::Continue
        })
    });
    if let Some(mut items) = feed.held.lock().unwrap().take() {
        let path = |e: &Entry| PathBuf::from(String::from_utf8_lossy(&e.text).into_owned());
        items.sort_by_cached_key(path);
        corpus.extend(items);
    }
    Ok(())
}

fn feed_batch(batch: &mut Batch) -> bool {
    batch.feed.push(std::mem::take(&mut batch.items))
}

/// 1-based byte columns covered by every match of `opts.pattern` in `line`.
pub fn line_positions(opts: &WalkOptions, line: &[u8]) -> Result<Vec<u32>, String> {
    let mut out = Vec::new();
    let _ = opts.matcher()?.find_iter(line, |m| {
        out.extend(m.start() as u32 + 1..=m.end() as u32);
        true
    });
    Ok(out)
}

/// Stream grep matches (`path:line:col:text`) into `corpus`, one entry per matching line.
pub fn stream_grep(
    opts: &WalkOptions,
    corpus: &Corpus,
    cancel: &AtomicBool,
    notify: &(dyn Fn() + Sync),
) -> Result<(), String> {
    let matcher = opts.matcher()?;
    let feed = feed(corpus, notify, opts.limit);
    opts.walker()?.build_parallel().run(|| {
        let matcher = matcher.clone();
        let feed = &feed;
        let mut searcher = SearcherBuilder::new()
            .binary_detection(BinaryDetection::quit(b'\x00'))
            .line_number(true)
            .build();
        Box::new(move |entry| {
            if cancel.load(Ordering::Relaxed) {
                return WalkState::Quit;
            }
            let Ok(entry) = entry else { return WalkState::Continue };
            if !entry.file_type().is_some_and(|t| t.is_file()) {
                return WalkState::Continue;
            }
            let path = opts.display(entry.path());
            let mut items = Vec::new();
            let mut more = true;
            let _ = searcher.search_path(
                &matcher,
                entry.path(),
                Bytes(|lnum, line| {
                    if cancel.load(Ordering::Relaxed) {
                        return Ok(false);
                    }
                    let line = line.strip_suffix(b"\n").unwrap_or(line);
                    let line = line.strip_suffix(b"\r").unwrap_or(line);
                    let (start, end) = match matcher.find(line) {
                        Ok(Some(m)) => (m.start(), m.end()),
                        _ => (0, 0),
                    };
                    let mut text = path.clone();
                    text.extend_from_slice(format!(":{lnum}:{}:", start + 1).as_bytes());
                    text.extend_from_slice(&line[..line.len().min(MAX_COLUMNS)]);
                    items.push(Entry {
                        file_len: path.len() as u32,
                        line: lnum as u32,
                        col: start as u32 + 1,
                        end_col: end as u32 + 1,
                        ..Entry::new(text, true, 0.0)
                    });
                    // A huge single file must still stream.
                    if items.len() >= 1024 {
                        more = feed.push(std::mem::take(&mut items));
                    }
                    Ok(more)
                }),
            );
            if more { more = feed.push(items) }
            if more { WalkState::Continue } else { WalkState::Quit }
        })
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn opts(pattern: &str) -> MatchOptions {
        MatchOptions {
            pattern: pattern.into(),
            sort: Sort::ScoreLen,
            sort_empty: false,
        }
    }

    fn corpus(files: &[&str]) -> Corpus {
        let c = Corpus::default();
        c.extend(files.iter().map(|f| Entry::file(f.as_bytes().to_vec())).collect());
        c
    }

    fn run(c: &Corpus, pattern: &str) -> Vec<String> {
        assert!(c.run_match(&opts(pattern), &AtomicBool::new(false)));
        (0..c.count())
            .map(|r| String::from_utf8(c.get(c.at(r).unwrap()).unwrap().text.to_vec()).unwrap())
            .collect()
    }

    // Expected values computed with snacks.picker.core.matcher on the same inputs.
    #[test]
    fn scores_like_snacks() {
        let score = |p: &str, s: &str| {
            Pattern::parse(p).score(true, |_| Some(s.as_bytes()))
        };
        for (p, s, want) in [
            ("foo", "lua/foo.lua", 90.0),
            ("abc", "a/b/c", 80.0),
            ("fb", "fooBar", 61.0),
            ("'ridge", "lua/bridge.lua", 102.0),
            ("^lua", "lua/bridge.lua", 88.0),
            ("lua$", "lua/bridge.lua", 86.0),
            ("!foo", "bar", 1000.0),
        ] {
            assert_eq!(score(p, s), want, "{p} on {s}");
        }
    }

    #[test]
    fn pattern_syntax() {
        let c = corpus(&["src/main.rs", "src/lib.rs", "lua/init.lua", "docs/main.md"]);
        assert_eq!(run(&c, "main !md"), ["src/main.rs"]);
        assert_eq!(run(&c, "file:lua$"), ["lua/init.lua"]);
        assert_eq!(run(&c, "lib | init").len(), 2);
        assert_eq!(run(&c, "'main'").len(), 2);
        assert_eq!(run(&c, "^docs"), ["docs/main.md"]);
        assert_eq!(run(&c, "src/main.rs:12:3"), ["src/main.rs"]);
        assert_eq!(Pattern::parse("src/main.rs:12:3").pos, Some((12, 3)));
        assert_eq!(Pattern::parse("init.lua:7").pos, Some((7, 0)));
        assert_eq!(run(&c, "").len(), 4);
        assert_eq!(run(&c, "MAIN").len(), 0);
    }

    #[test]
    fn matching_is_incremental() {
        let c = corpus(&["xmain.rs"]);
        assert_eq!(run(&c, "main"), ["xmain.rs"]);
        c.extend(vec![Entry::file(b"main.rs".to_vec())]);
        assert_eq!(run(&c, "main"), ["main.rs", "xmain.rs"]);
    }

    #[test]
    fn positions_are_byte_offsets() {
        let p = Pattern::parse("br 'lua");
        assert_eq!(p.positions(b"bridge.lua", None, true), [0, 1, 7, 8, 9]);
        assert_eq!(Pattern::parse("file:x").positions(b"x", Some("file"), true), [0]);
    }

    #[test]
    fn streams_files_and_grep() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        std::fs::create_dir(root.join(".git")).unwrap();
        for (f, s) in [
            (".gitignore", "skip.txt\n"),
            (".hidden", "needle\n"),
            ("skip.txt", "needle\n"),
            ("a.txt", "x\n  Needle needle\n"),
            ("b.lua", "needle"),
        ] {
            std::fs::write(root.join(f), s).unwrap();
        }
        let list = |o: WalkOptions, grep: bool| {
            let c = Corpus::default();
            let o = WalkOptions { cwd: root.into(), ..o };
            let cancel = AtomicBool::new(false);
            if grep {
                stream_grep(&o, &c, &cancel, &|| {}).unwrap();
            } else {
                stream_files(&o, &c, &cancel, &|| {}).unwrap();
            }
            let mut out: Vec<String> = (0..c.len())
                .map(|i| String::from_utf8(c.get(i).unwrap().text.to_vec()).unwrap())
                .collect();
            out.sort();
            out
        };
        assert_eq!(list(WalkOptions::default(), false), ["a.txt", "b.lua"]);
        let all = WalkOptions { hidden: true, ignored: true, ..Default::default() };
        assert_eq!(list(all, false).len(), 5);
        let needle = WalkOptions { pattern: "needle".into(), ..Default::default() };
        assert_eq!(list(needle.clone(), true), ["a.txt:2:3:  Needle needle", "b.lua:1:1:needle"]);
        let lua = WalkOptions { types: vec!["lua".into()], ..needle.clone() };
        assert_eq!(list(lua, true).len(), 1);
        let glob = WalkOptions { globs: vec!["a.*".into()], ..needle.clone() };
        assert_eq!(list(glob, true).len(), 1);
        let paths = WalkOptions { paths: vec![root.join("b.lua")], ..needle };
        assert!(list(paths, true)[0].starts_with('/'));
    }
}
