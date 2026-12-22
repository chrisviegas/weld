use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

use globset::{Glob, GlobMatcher};
use grep_matcher::{Captures, Matcher as GrepMatcher};
use grep_regex::{RegexMatcher, RegexMatcherBuilder};
use ignore::WalkBuilder;
use serde::{Deserialize, Serialize};
use tempfile::NamedTempFile;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReplaceOptions {
    pub root: PathBuf,
    pub pattern: String,
    pub replacement: String,
    pub glob: Option<String>,
    pub fixed_strings: bool,
    pub case_sensitive: Option<bool>,
    pub max_matches: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ReplacePreviewMatch {
    pub path: String,
    pub line: u64,
    pub column: usize,
    pub before: String,
    pub after: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ReplacePreviewResult {
    pub root: String,
    pub pattern: String,
    pub replacement: String,
    pub files_matched: usize,
    pub total_matches: usize,
    pub matches: Vec<ReplacePreviewMatch>,
    pub truncated: bool,
    pub cancelled: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ReplaceApplyResult {
    pub files_changed: usize,
    pub replacements: usize,
    pub changed_paths: Vec<String>,
    pub errors: Vec<String>,
    pub cancelled: bool,
}

fn build_matcher(opts: &ReplaceOptions) -> Result<RegexMatcher, String> {
    let mut builder = RegexMatcherBuilder::new();
    builder.fixed_strings(opts.fixed_strings);
    match opts.case_sensitive {
        Some(true) => {
            builder.case_insensitive(false);
        }
        Some(false) => {
            builder.case_insensitive(true);
        }
        None => {
            builder.case_smart(true);
        }
    }
    builder
        .build(&opts.pattern)
        .map_err(|e| format!("invalid pattern: {e}"))
}

fn build_glob(glob: &Option<String>) -> Result<Option<GlobMatcher>, String> {
    let Some(raw) = glob.as_deref().map(str::trim).filter(|s| !s.is_empty()) else {
        return Ok(None);
    };
    let pattern = if raw.contains('/') || raw.starts_with("**/") {
        raw.to_string()
    } else {
        format!("**/{raw}")
    };
    let compiled = Glob::new(&pattern)
        .map_err(|e| format!("invalid glob '{raw}': {e}"))?
        .compile_matcher();
    Ok(Some(compiled))
}

/// Expand `$0`, `$1`..`$9`, `${1}`, and `$$` in regex mode; verbatim in fixed-strings mode.
fn append_replacement<C: Captures>(
    replacement: &[u8],
    haystack: &[u8],
    caps: &C,
    fixed_strings: bool,
    dst: &mut Vec<u8>,
) {
    if fixed_strings || !replacement.contains(&b'$') {
        dst.extend_from_slice(replacement);
        return;
    }

    let mut i = 0;
    while i < replacement.len() {
        if replacement[i] != b'$' {
            dst.push(replacement[i]);
            i += 1;
            continue;
        }
        if i + 1 >= replacement.len() {
            dst.push(b'$');
            break;
        }
        let next = replacement[i + 1];
        if next == b'$' {
            dst.push(b'$');
            i += 2;
        } else if next.is_ascii_digit() {
            let start = i + 1;
            let mut end = start;
            while end < replacement.len() && replacement[end].is_ascii_digit() {
                end += 1;
            }
            if let Ok(idx) = std::str::from_utf8(&replacement[start..end])
                .unwrap_or("")
                .parse::<usize>()
            {
                if let Some(m) = caps.get(idx) {
                    dst.extend_from_slice(&haystack[m.start()..m.end()]);
                }
            }
            i = end;
        } else if next == b'{' {
            if let Some(close_rel) = replacement[i + 2..].iter().position(|&b| b == b'}') {
                let inner = &replacement[i + 2..i + 2 + close_rel];
                if let Ok(idx) = std::str::from_utf8(inner).unwrap_or("").parse::<usize>() {
                    if let Some(m) = caps.get(idx) {
                        dst.extend_from_slice(&haystack[m.start()..m.end()]);
                    }
                }
                i = i + 2 + close_rel + 1;
            } else {
                dst.push(b'$');
                i += 1;
            }
        } else {
            dst.push(b'$');
            i += 1;
        }
    }
}

fn replace_line(
    matcher: &RegexMatcher,
    line: &str,
    replacement: &[u8],
    fixed_strings: bool,
) -> Option<(usize, usize, String)> {
    let bytes = line.as_bytes();
    let first = matcher.find(bytes).ok()??;
    let mut caps = matcher.new_captures().ok()?;
    let mut out = Vec::with_capacity(bytes.len() + replacement.len());
    let mut count = 0usize;
    matcher
        .replace_with_captures(bytes, &mut caps, &mut out, |c, dst| {
            count += 1;
            append_replacement(replacement, bytes, c, fixed_strings, dst);
            true
        })
        .ok()?;
    let after = String::from_utf8(out).ok()?;
    Some((first.start() + 1, count, after))
}

fn walk_candidate_files(
    root: &Path,
    glob: Option<&GlobMatcher>,
    cancel: &AtomicBool,
) -> Result<(Vec<(PathBuf, String)>, bool), String> {
    if !root.exists() {
        return Err(format!("root path does not exist: {}", root.display()));
    }

    let walker = WalkBuilder::new(root)
        .hidden(false)
        .git_ignore(true)
        .git_global(true)
        .git_exclude(true)
        .filter_entry(|entry| entry.file_name() != ".git")
        .build();

    let mut files = Vec::new();
    let mut cancelled = false;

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
        let path = entry.into_path();
        let rel = path
            .strip_prefix(root)
            .unwrap_or(&path)
            .to_string_lossy()
            .into_owned();
        if let Some(g) = glob {
            if !g.is_match(&rel) {
                continue;
            }
        }
        files.push((path, rel));
    }

    files.sort_by(|a, b| a.1.cmp(&b.1));
    Ok((files, cancelled))
}

/// Preview search-and-replace matches across `.gitignore`-filtered files without modifying disk.
pub fn preview_replace(
    opts: &ReplaceOptions,
    cancel: &AtomicBool,
) -> Result<ReplacePreviewResult, String> {
    if opts.pattern.is_empty() {
        return Ok(ReplacePreviewResult {
            root: opts.root.to_string_lossy().into_owned(),
            pattern: String::new(),
            replacement: opts.replacement.clone(),
            files_matched: 0,
            total_matches: 0,
            matches: Vec::new(),
            truncated: false,
            cancelled: false,
        });
    }

    let matcher = build_matcher(opts)?;
    let glob = build_glob(&opts.glob)?;
    let (files, mut cancelled) = walk_candidate_files(&opts.root, glob.as_ref(), cancel)?;

    let mut matches = Vec::new();
    let mut files_matched = 0usize;
    let mut total_matches = 0usize;
    let mut truncated = false;
    let rep_bytes = opts.replacement.as_bytes();

    for (path, rel) in files {
        if cancel.load(Ordering::Relaxed) {
            cancelled = true;
            break;
        }
        let Ok(raw) = fs::read(&path) else { continue };
        if raw.contains(&0) {
            continue;
        }
        let Ok(text) = String::from_utf8(raw) else { continue };

        let mut file_hit = false;
        for (idx, piece) in text.split_inclusive('\n').enumerate() {
            if cancel.load(Ordering::Relaxed) {
                cancelled = true;
                break;
            }
            let line = piece
                .strip_suffix("\r\n")
                .or_else(|| piece.strip_suffix('\n'))
                .unwrap_or(piece);
            if let Some((col, count, after)) =
                replace_line(&matcher, line, rep_bytes, opts.fixed_strings)
            {
                if !file_hit {
                    file_hit = true;
                    files_matched += 1;
                }
                total_matches += count;
                matches.push(ReplacePreviewMatch {
                    path: rel.clone(),
                    line: (idx + 1) as u64,
                    column: col,
                    before: line.to_string(),
                    after,
                });
                if opts.max_matches > 0 && matches.len() >= opts.max_matches {
                    truncated = true;
                    break;
                }
            }
        }
        if truncated || cancelled {
            break;
        }
    }

    Ok(ReplacePreviewResult {
        root: opts.root.to_string_lossy().into_owned(),
        pattern: opts.pattern.clone(),
        replacement: opts.replacement.clone(),
        files_matched,
        total_matches,
        matches,
        truncated,
        cancelled,
    })
}

/// Apply search-and-replace atomically via `tempfile::NamedTempFile` in each file's parent directory.
pub fn apply_replace(
    opts: &ReplaceOptions,
    cancel: &AtomicBool,
) -> Result<ReplaceApplyResult, String> {
    if opts.pattern.is_empty() {
        return Ok(ReplaceApplyResult {
            files_changed: 0,
            replacements: 0,
            changed_paths: Vec::new(),
            errors: Vec::new(),
            cancelled: false,
        });
    }

    let matcher = build_matcher(opts)?;
    let glob = build_glob(&opts.glob)?;
    let (files, mut cancelled) = walk_candidate_files(&opts.root, glob.as_ref(), cancel)?;

    let mut files_changed = 0usize;
    let mut replacements = 0usize;
    let mut changed_paths = Vec::new();
    let mut errors = Vec::new();
    let rep_bytes = opts.replacement.as_bytes();

    for (path, rel) in files {
        if cancel.load(Ordering::Relaxed) {
            cancelled = true;
            break;
        }
        let raw = match fs::read(&path) {
            Ok(b) => b,
            Err(e) => {
                errors.push(format!("{rel}: read failed: {e}"));
                continue;
            }
        };
        if raw.contains(&0) {
            continue;
        }
        let Ok(text) = String::from_utf8(raw) else { continue };

        let mut file_replacements = 0usize;
        let mut rebuilt = String::with_capacity(text.len());
        for piece in text.split_inclusive('\n') {
            let (body, ending) = if let Some(s) = piece.strip_suffix("\r\n") {
                (s, "\r\n")
            } else if let Some(s) = piece.strip_suffix('\n') {
                (s, "\n")
            } else {
                (piece, "")
            };
            if let Some((_, count, after)) =
                replace_line(&matcher, body, rep_bytes, opts.fixed_strings)
            {
                file_replacements += count;
                rebuilt.push_str(&after);
            } else {
                rebuilt.push_str(body);
            }
            rebuilt.push_str(ending);
        }

        if file_replacements == 0 || rebuilt == text {
            continue;
        }

        let before_meta = fs::metadata(&path).ok();
        let before_sig = before_meta.as_ref().map(|m| (m.len(), m.modified().ok()));
        let perms = before_meta.map(|m| m.permissions());

        if cancel.load(Ordering::Relaxed) {
            cancelled = true;
            break;
        }

        let parent = path.parent().unwrap_or_else(|| Path::new("."));
        let write_outcome: Result<(), String> = (|| {
            if let Some(expected) = before_sig {
                if let Ok(now_meta) = fs::metadata(&path) {
                    let now_sig = (now_meta.len(), now_meta.modified().ok());
                    if now_sig != expected {
                        return Err("file changed on disk concurrently; skipped".to_string());
                    }
                }
            }
            if cancel.load(Ordering::Relaxed) {
                return Err("cancelled before persist".to_string());
            }
            let mut tmp =
                NamedTempFile::new_in(parent).map_err(|e| format!("tempfile create failed: {e}"))?;
            tmp.write_all(rebuilt.as_bytes())
                .map_err(|e| format!("tempfile write failed: {e}"))?;
            tmp.as_file()
                .sync_all()
                .map_err(|e| format!("tempfile sync failed: {e}"))?;
            if let Some(p) = perms {
                let _ = tmp.as_file().set_permissions(p);
            }
            if cancel.load(Ordering::Relaxed) {
                return Err("cancelled before persist".to_string());
            }
            tmp.persist(&path)
                .map_err(|e| format!("atomic persist failed: {}", e.error))?;
            Ok(())
        })();

        match write_outcome {
            Ok(()) => {
                files_changed += 1;
                replacements += file_replacements;
                changed_paths.push(rel);
            }
            Err(e) => errors.push(format!("{rel}: {e}")),
        }
    }

    Ok(ReplaceApplyResult {
        files_changed,
        replacements,
        changed_paths,
        errors,
        cancelled,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn preview_and_apply_regex_captures_and_glob() {
        let dir = tempdir().unwrap();
        fs::write(dir.path().join("a.lua"), "local foo_1 = 1\nlocal foo_2 = 2\n").unwrap();
        fs::write(dir.path().join("b.txt"), "local foo_9 = 9\n").unwrap();
        fs::write(dir.path().join("bin.dat"), b"\x00foo_3\x00").unwrap();

        let opts = ReplaceOptions {
            root: dir.path().to_path_buf(),
            pattern: "foo_([0-9]+)".to_string(),
            replacement: "bar_$1".to_string(),
            glob: Some("*.lua".to_string()),
            fixed_strings: false,
            case_sensitive: None,
            max_matches: 100,
        };

        let cancel = AtomicBool::new(false);
        let preview = preview_replace(&opts, &cancel).unwrap();
        assert_eq!(preview.files_matched, 1);
        assert_eq!(preview.total_matches, 2);
        assert_eq!(preview.matches[0].before, "local foo_1 = 1");
        assert_eq!(preview.matches[0].after, "local bar_1 = 1");

        let applied = apply_replace(&opts, &cancel).unwrap();
        assert_eq!(applied.files_changed, 1);
        assert_eq!(applied.replacements, 2);
        assert!(applied.errors.is_empty());

        assert_eq!(
            fs::read_to_string(dir.path().join("a.lua")).unwrap(),
            "local bar_1 = 1\nlocal bar_2 = 2\n"
        );
        // Unmatched glob file remains untouched
        assert_eq!(
            fs::read_to_string(dir.path().join("b.txt")).unwrap(),
            "local foo_9 = 9\n"
        );
    }

    #[test]
    fn fixed_strings_keeps_dollar_literal() {
        let dir = tempdir().unwrap();
        fs::write(dir.path().join("cost.txt"), "price is foo.bar\n").unwrap();

        let opts = ReplaceOptions {
            root: dir.path().to_path_buf(),
            pattern: "foo.bar".to_string(),
            replacement: "$100".to_string(),
            glob: None,
            fixed_strings: true,
            case_sensitive: Some(true),
            max_matches: 50,
        };
        let cancel = AtomicBool::new(false);
        let applied = apply_replace(&opts, &cancel).unwrap();
        assert_eq!(applied.replacements, 1);
        assert_eq!(
            fs::read_to_string(dir.path().join("cost.txt")).unwrap(),
            "price is $100\n"
        );
    }

    #[test]
    fn preview_and_apply_agree_on_trailing_newline() {
        let dir = tempdir().unwrap();
        fs::write(dir.path().join("one.txt"), "foo\n").unwrap();
        let opts = ReplaceOptions {
            root: dir.path().to_path_buf(),
            pattern: "^".to_string(),
            replacement: "> ".to_string(),
            glob: None,
            fixed_strings: false,
            case_sensitive: None,
            max_matches: 50,
        };
        let cancel = AtomicBool::new(false);
        let preview = preview_replace(&opts, &cancel).unwrap();
        assert_eq!(preview.total_matches, 1);
        assert_eq!(preview.matches.len(), 1);
        let applied = apply_replace(&opts, &cancel).unwrap();
        assert_eq!(applied.replacements, 1);
        assert_eq!(fs::read_to_string(dir.path().join("one.txt")).unwrap(), "> foo\n");
    }
}
