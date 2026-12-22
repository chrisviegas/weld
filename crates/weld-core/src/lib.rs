use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

use grep_matcher::Matcher as GrepMatcher;
use grep_regex::RegexMatcherBuilder;
use grep_searcher::sinks::UTF8;
use grep_searcher::{BinaryDetection, SearcherBuilder};
use ignore::WalkBuilder;
use nucleo_matcher::pattern::{CaseMatching, Normalization, Pattern};
use nucleo_matcher::{Config, Matcher, Utf32Str};
use serde::{Deserialize, Serialize};

pub mod complete;
pub mod explorer;
pub mod git;
pub mod lint;
pub mod markdown;
pub mod replace;
pub mod snippets;
pub mod store;
pub mod theme;
pub mod visuals;

pub use complete::{CompletionEntry, CompletionMatch, Frecency};
pub use explorer::{DirEntryItem, GitStatusMap, git_status_tree, list_dir};
pub use git::{TodoMatch, git_branch, scan_todos};
pub use lint::{LintDiagnostic, LintRequest, LintResult, run_lint};
pub use markdown::render_markdown_html;
pub use replace::{
    ReplaceApplyResult, ReplaceOptions, ReplacePreviewMatch, ReplacePreviewResult, apply_replace,
    preview_replace,
};
pub use snippets::{SnippetEntry, query_snippets, snippets_for_ft};
pub use store::{read_optional, write_atomic};
pub use theme::{DerivedColors, ThemeData, ThemePalette, load_theme};
pub use visuals::{ColorSpan, scan_colors};

pub const VERSION: &str = env!("CARGO_PKG_VERSION");

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct RankedItem {
    pub index: usize,
    pub score: u32,
    pub text: String,
    /// 0-based UTF-8 byte offsets of matched characters in `text`.
    pub positions: Vec<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct GrepMatch {
    pub path: String,
    pub line: u64,
    /// 1-based UTF-8 byte column of the start of the match.
    pub column: usize,
    /// 1-based exclusive UTF-8 byte column of the end of the match.
    pub end_column: usize,
    pub text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct FilesResult {
    pub root: String,
    pub files: Vec<String>,
    pub truncated: bool,
    pub cancelled: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct GrepResult {
    pub root: String,
    pub pattern: String,
    pub matches: Vec<GrepMatch>,
    pub truncated: bool,
    pub cancelled: bool,
}

fn char_indices_to_byte_positions(text: &str, char_positions: &[u32]) -> Vec<u32> {
    if char_positions.is_empty() {
        return Vec::new();
    }
    if text.is_ascii() {
        return char_positions.to_vec();
    }
    let byte_offsets: Vec<u32> = text.char_indices().map(|(b, _)| b as u32).collect();
    char_positions
        .iter()
        .filter_map(|&ci| byte_offsets.get(ci as usize).copied())
        .collect()
}

/// Fuzzy-rank `items` against `query` using nucleo-matcher (smart case + path bonus),
/// returning matched UTF-8 byte positions for UI highlighting.
pub fn fuzzy_rank(query: &str, items: &[String], limit: usize) -> Vec<RankedItem> {
    if limit == 0 || items.is_empty() {
        return Vec::new();
    }

    if query.is_empty() {
        return items
            .iter()
            .enumerate()
            .take(limit)
            .map(|(index, text)| RankedItem {
                index,
                score: 0,
                text: text.clone(),
                positions: Vec::new(),
            })
            .collect();
    }

    let mut matcher = Matcher::new(Config::DEFAULT.match_paths());
    // Disable grapheme normalization mismatch so `indices()` char positions always align
    // 1:1 with `text.char_indices()` even on decomposed Unicode (e.g. `a` + U+0301).
    let pattern = Pattern::parse(query, CaseMatching::Smart, Normalization::Never);
    let mut utf32_buf = Vec::new();
    let mut char_pos_buf = Vec::new();

    let mut scored: Vec<RankedItem> = items
        .iter()
        .enumerate()
        .filter_map(|(index, text)| {
            char_pos_buf.clear();
            let haystack = Utf32Str::new(text, &mut utf32_buf);
            let score = pattern.indices(haystack, &mut matcher, &mut char_pos_buf)?;
            char_pos_buf.sort_unstable();
            char_pos_buf.dedup();
            let positions = char_indices_to_byte_positions(text, &char_pos_buf);
            Some(RankedItem {
                index,
                score,
                text: text.clone(),
                positions,
            })
        })
        .collect();

    scored.sort_by(|a, b| {
        b.score
            .cmp(&a.score)
            .then_with(|| a.text.len().cmp(&b.text.len()))
            .then_with(|| a.index.cmp(&b.index))
    });
    scored.truncate(limit);
    scored
}

/// Walk `root` respecting `.gitignore` and return relative paths, aborting promptly when `cancel` is set.
pub fn list_files(root: &Path, max_results: usize, cancel: &AtomicBool) -> Result<FilesResult, String> {
    if !root.exists() {
        return Err(format!("root path does not exist: {}", root.display()));
    }

    let mut files = Vec::new();
    let mut truncated = false;
    let mut cancelled = false;

    let walker = WalkBuilder::new(root)
        .hidden(false)
        .git_ignore(true)
        .git_global(true)
        .git_exclude(true)
        .filter_entry(|entry| entry.file_name() != ".git")
        .build();

    for entry in walker {
        if cancel.load(Ordering::Relaxed) {
            cancelled = true;
            break;
        }
        let Ok(entry) = entry else { continue };
        let Some(ft) = entry.file_type() else { continue };
        if !ft.is_file() {
            continue;
        }
        let rel = entry
            .path()
            .strip_prefix(root)
            .unwrap_or(entry.path())
            .to_string_lossy()
            .into_owned();
        files.push(rel);
        if max_results > 0 && files.len() >= max_results {
            truncated = true;
            break;
        }
    }

    files.sort();
    Ok(FilesResult {
        root: root.to_string_lossy().into_owned(),
        files,
        truncated,
        cancelled,
    })
}

/// Regex grep across `.gitignore`-filtered files under `root`, with cooperative cancellation.
pub fn grep_files(
    root: &Path,
    pattern: &str,
    max_results: usize,
    cancel: &AtomicBool,
) -> Result<GrepResult, String> {
    if !root.exists() {
        return Err(format!("root path does not exist: {}", root.display()));
    }
    if pattern.is_empty() {
        return Ok(GrepResult {
            root: root.to_string_lossy().into_owned(),
            pattern: String::new(),
            matches: Vec::new(),
            truncated: false,
            cancelled: false,
        });
    }

    let matcher = RegexMatcherBuilder::new()
        .case_smart(true)
        .build(pattern)
        .map_err(|e| format!("invalid regex: {e}"))?;

    let mut searcher = SearcherBuilder::new()
        .binary_detection(BinaryDetection::quit(b'\x00'))
        .line_number(true)
        .build();

    let mut matches = Vec::new();
    let mut truncated = false;
    let mut cancelled = false;

    let walker = WalkBuilder::new(root)
        .hidden(false)
        .git_ignore(true)
        .git_global(true)
        .git_exclude(true)
        .filter_entry(|entry| entry.file_name() != ".git")
        .build();

    for entry in walker {
        if cancel.load(Ordering::Relaxed) {
            cancelled = true;
            break;
        }
        let Ok(entry) = entry else { continue };
        let Some(ft) = entry.file_type() else { continue };
        if !ft.is_file() {
            continue;
        }

        let path: PathBuf = entry.into_path();
        let rel = path
            .strip_prefix(root)
            .unwrap_or(&path)
            .to_string_lossy()
            .into_owned();

        let _ = searcher.search_path(
            &matcher,
            &path,
            UTF8(|lnum, line| {
                if cancel.load(Ordering::Relaxed) {
                    cancelled = true;
                    return Ok(false);
                }
                let trimmed = line.trim_end_matches(['\r', '\n']);
                let (col, end_col) = match matcher.find(trimmed.as_bytes()) {
                    Ok(Some(m)) => (m.start() + 1, m.end() + 1),
                    _ => (1, 1),
                };
                matches.push(GrepMatch {
                    path: rel.clone(),
                    line: lnum,
                    column: col,
                    end_column: end_col,
                    text: trimmed.to_string(),
                });
                if max_results > 0 && matches.len() >= max_results {
                    truncated = true;
                    return Ok(false);
                }
                Ok(true)
            }),
        );

        if truncated || cancelled {
            break;
        }
    }

    Ok(GrepResult {
        root: root.to_string_lossy().into_owned(),
        pattern: pattern.to_string(),
        matches,
        truncated,
        cancelled,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use tempfile::tempdir;

    #[test]
    fn fuzzy_rank_prefers_closer_match() {
        let items = vec![
            "crates/weld-core/src/lib.rs".to_string(),
            "docs/01-lazyvim-native-inventory.md".to_string(),
            "lua/weld/bridge.lua".to_string(),
        ];
        let ranked = fuzzy_rank("brdg", &items, 10);
        assert_eq!(ranked.len(), 1);
        assert_eq!(ranked[0].text, "lua/weld/bridge.lua");
        assert!(ranked[0].score > 0);
        // "lua/weld/bridge.lua" -> b(9), r(10), d(12), g(13)
        assert_eq!(ranked[0].positions, vec![9, 10, 12, 13]);
    }

    #[test]
    fn fuzzy_rank_utf8_byte_positions() {
        let items = vec!["café/bridge.lua".to_string()];
        let ranked = fuzzy_rank("brdg", &items, 10);
        assert_eq!(ranked.len(), 1);
        // "café/" is 6 bytes ("c"=0, "a"=1, "f"=2, "é"=3..4, "/"=5), so "b" starts at byte 6
        assert_eq!(ranked[0].positions, vec![6, 7, 9, 10]);
    }

    #[test]
    fn list_files_and_grep_work_and_respect_cancel() {
        let dir = tempdir().unwrap();
        fs::write(dir.path().join("alpha.rs"), "fn Hello_Weld() {}\n").unwrap();
        fs::write(dir.path().join("beta.txt"), "nothing here\n").unwrap();

        let cancel = AtomicBool::new(false);
        let listed = list_files(dir.path(), 100, &cancel).unwrap();
        assert_eq!(listed.files, vec!["alpha.rs", "beta.txt"]);
        assert!(!listed.cancelled);

        // Smart-case regex match finds exact 1-based byte columns even when case differs.
        let found = grep_files(dir.path(), "hello_[a-z]+", 100, &cancel).unwrap();
        assert_eq!(found.matches.len(), 1);
        assert_eq!(found.matches[0].path, "alpha.rs");
        assert_eq!(found.matches[0].line, 1);
        assert_eq!(found.matches[0].column, 4);
        assert_eq!(found.matches[0].end_column, 14);

        cancel.store(true, Ordering::Relaxed);
        let cancelled = list_files(dir.path(), 100, &cancel).unwrap();
        assert!(cancelled.cancelled);
    }
}
