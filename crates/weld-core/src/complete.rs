//! Completion matching. Derived from blink.cmp (MIT, Liam Dyer) and its matcher frizbee (MIT, Liam Dyer):
//! same scores, typo tolerance, keyword ranges and frecency, so items rank in the same order.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::store::{read_optional, write_atomic};

const MATCH: u16 = 12;
const MISMATCH: u16 = 6;
const GAP_OPEN: u16 = 5;
const GAP_EXTEND: u16 = 1;
const PREFIX_BONUS: u16 = 12;
const DELIMITER_BONUS: u16 = 4;
const CAPITAL_BONUS: u16 = 4;
const CASE_BONUS: u16 = 4;
const EXACT_BONUS: u16 = 8;
const MAX_HAYSTACK: usize = 512;
const SNIPPET_KIND: u32 = 15;
const SNIPPET_OFFSET: i32 = -3;

#[derive(Debug, Clone, Default)]
pub struct CompletionEntry {
    pub label: String,
    pub filter_text: Option<String>,
    pub sort_text: Option<String>,
    pub insert_text: Option<String>,
    pub kind: u32,
    pub score_offset: i32,
    pub source: String,
}

impl CompletionEntry {
    fn text(&self) -> &str {
        self.filter_text.as_deref().unwrap_or(&self.label)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CompletionMatch {
    pub list: usize,
    pub index: usize,
    pub score: i32,
    pub exact: bool,
}

// Keyword under the cursor -------------------------------------------------

fn is_word(c: char) -> bool {
    c.is_alphabetic() || c.is_ascii_digit() || c == '_'
}

fn is_keyword(c: char) -> bool {
    is_word(c) || c == '-'
}

/// Byte range of the keyword that ends at byte `col`.
pub fn keyword_range(line: &str, col: usize) -> (usize, usize) {
    let mut col = col.min(line.len());
    while !line.is_char_boundary(col) {
        col += 1;
    }
    let mut start = col;
    for (at, c) in line[..col].char_indices().rev() {
        if !is_keyword(c) {
            break;
        }
        // A keyword never starts with a hyphen.
        if c != '-' {
            start = at;
        }
    }
    (start, col)
}

fn is_boundary(text: &[u8], at: usize) -> bool {
    if at == 0 {
        return true;
    }
    let (Some(prev), Some(cur)) = (text.get(at - 1), text.get(at)) else {
        return false;
    };
    (!prev.is_ascii_uppercase() && cur.is_ascii_uppercase())
        || !cur.is_ascii_alphanumeric()
        || (!prev.is_ascii_alphabetic() && cur.is_ascii_alphabetic())
        || (!prev.is_ascii_digit() && cur.is_ascii_digit())
}

/// Extend the keyword backwards over symbols the item also starts with (`str/tr` for `str/trim`).
fn item_range((start, end): (usize, usize), word: &str, line: &str) -> (usize, usize) {
    if start == 0 || word.chars().all(is_keyword) {
        return (start, end);
    }
    let (word, bytes) = (word.as_bytes(), line.as_bytes());
    let mut found = start;
    for at in (start.saturating_sub(word.len())..start).rev() {
        if !is_boundary(bytes, at) {
            continue;
        }
        if bytes[at].is_ascii_whitespace() {
            break;
        }
        if bytes[at..start] == word[..start - at] {
            found = at;
        }
    }
    (found, end)
}

/// Range to replace when an item brings no text edit of its own.
pub fn edit_range(item: &CompletionEntry, line: &str, col: usize) -> (usize, usize) {
    let keyword = keyword_range(line, col);
    let label = item_range(keyword, &item.label, line);
    let filter = item
        .filter_text
        .as_ref()
        .map_or(label, |text| item_range(keyword, text, line));
    let insert = item
        .insert_text
        .as_ref()
        .map_or(filter, |text| item_range(keyword, text, line));
    if item.kind == SNIPPET_KIND {
        label.min(filter).min(insert)
    } else {
        insert
    }
}

/// Unique words of a text, for the buffer source and the nearby-word bonus.
pub fn words(text: &str) -> HashSet<&str> {
    text.split(|c: char| !(is_keyword(c) || c == '\\'))
        .map(|w| w.trim_start_matches(|c: char| !(c.is_alphabetic() || c == '_')))
        .filter(|w| w.len() < 512 && w.chars().nth(2).is_some())
        .collect()
}

// Smith-Waterman -----------------------------------------------------------

#[derive(Default)]
struct Matcher {
    scores: Vec<u16>,
    hits: Vec<bool>,
}

fn may_match(needle: &[u8], haystack: &[u8], mut typos: usize) -> bool {
    if haystack.len() + typos < needle.len() {
        return false;
    }
    let mut from = 0;
    for n in needle {
        match haystack[from..]
            .iter()
            .position(|h| h.eq_ignore_ascii_case(n))
        {
            Some(at) => from += at + 1,
            None if typos == 0 => return false,
            None => {
                typos -= 1;
                from = 0;
            }
        }
    }
    true
}

impl Matcher {
    fn score(&mut self, needle: &[u8], haystack: &[u8]) -> u16 {
        let width = haystack.len() + 1;
        let size = width * (needle.len() + 1);
        self.scores.clear();
        self.scores.resize(size, 0);
        self.hits.clear();
        self.hits.resize(size, false);
        for (r, &n) in needle.iter().enumerate() {
            let (above, row) = (r * width, (r + 1) * width);
            let mut left = 0u16;
            for (c, &h) in haystack.iter().enumerate() {
                let hit = h.eq_ignore_ascii_case(&n);
                let diagonal = if hit {
                    let prev = c.checked_sub(1).map(|p| haystack[p]);
                    let mut bonus = MATCH;
                    if c == 0 {
                        bonus += PREFIX_BONUS;
                    }
                    let delimiter = |b: u8| b.is_ascii() && !b.is_ascii_alphanumeric();
                    if prev.is_some_and(delimiter) && !delimiter(h) {
                        bonus += DELIMITER_BONUS;
                    }
                    if h.is_ascii_uppercase() && prev.is_some_and(|p| p.is_ascii_lowercase()) {
                        bonus += CAPITAL_BONUS;
                    }
                    if h == n {
                        bonus += CASE_BONUS;
                    }
                    self.scores[above + c] + bonus
                } else {
                    self.scores[above + c].saturating_sub(MISMATCH)
                };
                let gap = |after_hit: bool| if after_hit { GAP_OPEN } else { GAP_EXTEND };
                let up = self.scores[above + c + 1].saturating_sub(gap(self.hits[above + c + 1]));
                let own = diagonal.max(up);
                self.scores[row + c + 1] = own.max(left);
                left = own
                    .saturating_sub(gap(hit))
                    .max(left.saturating_sub(GAP_EXTEND));
                self.hits[row + c + 1] = hit;
            }
        }
        self.scores[size - width..]
            .iter()
            .copied()
            .max()
            .unwrap_or(0)
    }

    /// Walk the best alignment back: matched byte offsets and how many needle bytes were not matched.
    fn path(&self, needle: usize, width: usize, score: u16) -> (Vec<usize>, usize) {
        let at = |r: usize, c: usize| self.scores[r * width + c];
        let (mut r, mut score, mut typos, mut offsets) = (needle, score, 0, Vec::new());
        let Some(mut c) = (1..width).find(|&c| at(r, c) == score) else {
            return (offsets, needle);
        };
        while r > 0 {
            if c == 0 || score == 0 {
                typos += r;
                break;
            }
            if self.hits[r * width + c] {
                offsets.push(c - 1);
                (r, c) = (r - 1, c - 1);
                score = at(r, c);
                continue;
            }
            let (diagonal, left, up) = (at(r - 1, c - 1), at(r, c - 1), at(r - 1, c));
            if diagonal >= left && diagonal >= up {
                typos += 1;
                (r, c, score) = (r - 1, c - 1, diagonal);
            } else if left >= up {
                (c, score) = (c - 1, left);
            } else {
                typos += 1;
                (r, score) = (r - 1, up);
            }
        }
        offsets.reverse();
        (offsets, typos)
    }

    fn matches(&mut self, needle: &[u8], haystack: &[u8], typos: usize) -> Option<(u16, bool)> {
        if needle.is_empty() {
            return Some((0, false));
        }
        let cut = &haystack[..haystack.len().min(MAX_HAYSTACK)];
        if !may_match(needle, cut, typos) {
            return None;
        }
        let score = self.score(needle, cut);
        if score == 0 || self.path(needle.len(), cut.len() + 1, score).1 > typos {
            return None;
        }
        let exact = needle == haystack;
        Some((score + if exact { EXACT_BONUS } else { 0 }, exact))
    }
}

/// Byte offsets of `label` that match the keyword before `col`.
pub fn matched_offsets(line: &str, col: usize, label: &str) -> Vec<usize> {
    let (start, end) = item_range(keyword_range(line, col), label, line);
    let (needle, label) = (&line.as_bytes()[start..end], label.as_bytes());
    let label = &label[..label.len().min(MAX_HAYSTACK)];
    if needle.is_empty() || label.is_empty() {
        return Vec::new();
    }
    let mut matcher = Matcher::default();
    let score = matcher.score(needle, label);
    if score == 0 {
        return Vec::new();
    }
    matcher.path(needle.len(), label.len() + 1, score).0
}

/// Rank several lists together: score, then sortText (none first), then list and position.
pub fn rank(
    lists: &[&[CompletionEntry]],
    line: &str,
    col: usize,
    nearby: &str,
    frecency: Option<&Frecency>,
) -> Vec<CompletionMatch> {
    let keyword = keyword_range(line, col);
    // One typo per four characters. blink.cmp also counts the byte in front of the keyword, which is
    // why a three letter word in the middle of a line already tolerates one.
    let typos = (keyword.1 - keyword.0.saturating_sub(1)) / 4;
    let typing = keyword.0 < keyword.1;
    let nearby = if typing {
        words(nearby)
    } else {
        HashSet::new()
    };
    let now = now();
    let mut matcher = Matcher::default();
    let mut found = Vec::new();
    for (list, items) in lists.iter().enumerate() {
        for (index, item) in items.iter().enumerate() {
            let (start, end) = item_range(keyword, item.text(), line);
            let needle = &line.as_bytes()[start..end];
            let Some((score, exact)) = matcher.matches(needle, item.text().as_bytes(), typos)
            else {
                continue;
            };
            let mut score = i32::from(score) + item.score_offset;
            if item.kind == SNIPPET_KIND {
                score += SNIPPET_OFFSET;
            }
            if typing {
                score += frecency.map_or(0, |f| f.score(item, now).min(6.0).round() as i32);
                score += if nearby.contains(item.text()) { 2 } else { 0 };
            }
            found.push(CompletionMatch {
                list,
                index,
                score,
                exact,
            });
        }
    }
    let sort_text = |m: &CompletionMatch| lists[m.list][m.index].sort_text.as_deref();
    found.sort_by(|a, b| {
        b.score
            .cmp(&a.score)
            .then_with(|| sort_text(a).cmp(&sort_text(b)))
    });
    found
}

// Frecency -----------------------------------------------------------------

/// Recently accepted items, decayed over time and shared between Neovim instances through one file.
pub struct Frecency {
    path: PathBuf,
    entries: HashMap<String, (u64, f64)>,
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

fn decayed((time, score): (u64, f64), now: u64) -> f64 {
    score * (1.0 / (1.0 + now.saturating_sub(time) as f64)).powf(0.2)
}

impl Frecency {
    pub fn load(path: &Path) -> Self {
        let text = read_optional(path).ok().flatten().unwrap_or_default();
        Self {
            path: path.to_path_buf(),
            entries: serde_json::from_str(&text).unwrap_or_default(),
        }
    }

    fn key(item: &CompletionEntry) -> String {
        format!("{}\t{}\t{}", item.source, item.kind, item.label)
    }

    fn score(&self, item: &CompletionEntry, now: u64) -> f64 {
        if self.entries.is_empty() {
            return 0.0;
        }
        self.entries
            .get(&Self::key(item))
            .map_or(0.0, |&e| decayed(e, now))
    }

    pub fn access(&mut self, item: &CompletionEntry) -> Result<(), String> {
        *self = Self::load(&self.path);
        let now = now();
        // Entries that no longer move an item by a point are dropped, which bounds the file.
        self.entries.retain(|_, e| decayed(*e, now) >= 0.5);
        let score = self.score(item, now) + 4.0;
        self.entries.insert(Self::key(item), (now, score));
        let text = serde_json::to_string(&self.entries).map_err(|e| e.to_string())?;
        write_atomic(&self.path, &text)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn item(label: &str) -> CompletionEntry {
        CompletionEntry {
            label: label.into(),
            ..Default::default()
        }
    }

    fn labels(line: &str, items: &[CompletionEntry]) -> Vec<String> {
        rank(&[items], line, line.len(), "", None)
            .into_iter()
            .map(|m| items[m.index].label.clone())
            .collect()
    }

    #[test]
    fn keyword_ranges() {
        assert_eq!(keyword_range("'вest'", 6), (1, 6));
        assert_eq!(keyword_range("a --foo-b", 9), (4, 9));
        assert_eq!(keyword_range("a -", 3), (3, 3));
        let guess =
            |line: &str, word: &str| item_range(keyword_range(line, line.len()), word, line);
        assert_eq!(guess("str/tr", "str/trim"), (0, 6));
        assert_eq!(guess("str/", "str/trim"), (0, 4));
        assert_eq!(guess("test/tr", "str/trim"), (5, 7));
        assert_eq!(guess("  ~f", "~foo"), (2, 4));
        assert_eq!(guess("~/.", ".config/"), (2, 3));
        assert_eq!(guess("~/.", "~/.config/"), (0, 3));
        assert_eq!(guess("'ta", "'tabline'"), (0, 3));
        assert_eq!(guess("guy mon", "guy montag"), (4, 7));
        assert_eq!(guess("~/.a123", "/.a123456"), (1, 7));
        assert_eq!(guess("çé/tr", "é/trim"), (2, 7));
    }

    #[test]
    fn scores_and_typos() {
        let mut m = Matcher::default();
        assert_eq!(m.matches(b"foo", b"foo", 0), Some((68, true)));
        assert_eq!(m.matches(b"foo", b"foobar", 0), Some((60, false)));
        assert_eq!(m.matches(b"foo", b"Foobar", 0), Some((56, false)));
        assert_eq!(m.matches(b"pirnt", b"print", 0), None);
        assert!(m.matches(b"pirnt", b"print", 1).is_some());
        assert_eq!(m.matches(b"xyz", b"print", 0), None);
        assert_eq!(matched_offsets("fb", 2, "foo_bar"), vec![0, 4]);
    }

    #[test]
    fn ranking() {
        let mut items = vec![item("reprint"), item("Print"), item("print"), item("nope")];
        assert_eq!(labels("pri", &items), ["print", "Print", "reprint"]);
        items = vec![item("pb"), item("pa"), item("pc")];
        items[0].sort_text = Some("2".into());
        items[1].sort_text = Some("1".into());
        assert_eq!(labels("p", &items), ["pc", "pa", "pb"]);
        assert_eq!(labels("", &items).len(), 3);
    }

    #[test]
    fn word_scan() {
        let mut found: Vec<_> = words("ab foo-bar 12abc çãoz foo-bar x")
            .into_iter()
            .collect();
        found.sort_unstable();
        assert_eq!(found, ["abc", "foo-bar", "çãoz"]);
    }

    #[test]
    fn frecency_moves_items_up() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("frecency.json");
        let items = [item("pra"), item("prb")];
        Frecency::load(&path).access(&items[1]).unwrap();
        let frecency = Frecency::load(&path);
        let ranked = rank(&[&items], "pr", 2, "", Some(&frecency));
        assert_eq!((ranked[0].index, ranked[0].score - ranked[1].score), (1, 4));
    }
}
