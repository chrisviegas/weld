use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TodoMatch {
    pub line: usize,
    pub col: usize,
    pub end_col: usize,
    pub tag: String,
}

/// Fast native `.git/HEAD` reader supporting normal repos and git worktrees (`gitdir:` file).
/// Walks upward from `start` to find the nearest `.git` entry. Zero subprocesses.
pub fn git_branch(start: &Path) -> Option<String> {
    let mut cur = if start.is_file() {
        start.parent()?
    } else {
        start
    };

    let git_dir: PathBuf = loop {
        let candidate = cur.join(".git");
        if candidate.is_dir() {
            break candidate;
        }
        if candidate.is_file() {
            let line = fs::read_to_string(&candidate).ok()?;
            let first = line.lines().next()?.trim();
            let raw = first.strip_prefix("gitdir:")?.trim();
            let p = Path::new(raw);
            break if p.is_absolute() {
                p.to_path_buf()
            } else {
                cur.join(p)
            };
        }
        cur = cur.parent()?;
    };

    let head = fs::read_to_string(git_dir.join("HEAD")).ok()?;
    let line = head.lines().next()?.trim();
    if let Some(branch) = line.strip_prefix("ref: refs/heads/") {
        Some(branch.to_string())
    } else if line.len() >= 8 {
        Some(line[..8].to_string())
    } else if !line.is_empty() {
        Some(line.to_string())
    } else {
        None
    }
}

const TODO_TAGS: &[&str] = &["FIXME", "TODO", "HACK", "WARN", "WARNING", "NOTE", "INFO", "PERF", "OPTIM", "BUG", "FIX"];

fn is_ident_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

/// Scan buffer text in native Rust for TODO/FIXME/HACK/WARN/NOTE/PERF/BUG tags (`TAG:` or `TAG(scope):`).
/// Returns 0-based line, 0-based start/end UTF-8 byte offsets, and canonical tag name.
pub fn scan_todos(text: &str) -> Vec<TodoMatch> {
    let mut out = Vec::new();
    for (line_idx, raw_line) in text.split('\n').enumerate() {
        let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
        let bytes = line.as_bytes();
        let len = bytes.len();
        let mut i = 0;

        while i < len {
            // Fast skip unless uppercase ASCII start of a known tag.
            let b = bytes[i];
            if !matches!(b, b'F' | b'T' | b'H' | b'W' | b'N' | b'I' | b'P' | b'O' | b'B') {
                i += 1;
                continue;
            }
            if i > 0 && is_ident_byte(bytes[i - 1]) {
                i += 1;
                continue;
            }

            let mut matched = false;
            for &tag in TODO_TAGS {
                let tlen = tag.len();
                if i + tlen < len && &bytes[i..i + tlen] == tag.as_bytes() {
                    let after = i + tlen;
                    // Match `TAG:` or `TAG(scope):`
                    let colon_end = if bytes[after] == b':' {
                        Some(after + 1)
                    } else if bytes[after] == b'(' {
                        let mut j = after + 1;
                        while j < len && bytes[j] != b')' && j - after <= 32 {
                            j += 1;
                        }
                        if j + 1 < len && bytes[j] == b')' && bytes[j + 1] == b':' {
                            Some(j + 2)
                        } else {
                            None
                        }
                    } else {
                        None
                    };

                    if let Some(end_col) = colon_end {
                        out.push(TodoMatch {
                            line: line_idx,
                            col: i,
                            end_col,
                            tag: tag.to_string(),
                        });
                        i = end_col;
                        matched = true;
                        break;
                    }
                }
            }
            if !matched {
                i += 1;
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn reads_normal_and_worktree_git_branch() {
        let dir = tempdir().unwrap();
        let git_dir = dir.path().join(".git");
        fs::create_dir(&git_dir).unwrap();
        fs::write(git_dir.join("HEAD"), "ref: refs/heads/feat/rust-core\n").unwrap();
        let sub = dir.path().join("src");
        fs::create_dir(&sub).unwrap();
        assert_eq!(git_branch(&sub).as_deref(), Some("feat/rust-core"));

        // Worktree style `.git` file
        let wt = tempdir().unwrap();
        let real_git = wt.path().join("real_git");
        fs::create_dir(&real_git).unwrap();
        fs::write(real_git.join("HEAD"), "abcdef1234567890\n").unwrap();
        let work = wt.path().join("work");
        fs::create_dir(&work).unwrap();
        fs::write(work.join(".git"), format!("gitdir: {}\n", real_git.display())).unwrap();
        assert_eq!(git_branch(&work).as_deref(), Some("abcdef12"));
    }

    #[test]
    fn scans_todos_with_and_without_scope() {
        let src = "-- TODO: wire rust\n-- FIXME(viegas): check edge\nlocal MY_TODO: x\n-- NOTE: ok\n";
        let hits = scan_todos(src);
        assert_eq!(hits.len(), 3);
        assert_eq!(hits[0], TodoMatch { line: 0, col: 3, end_col: 8, tag: "TODO".to_string() });
        assert_eq!(hits[1], TodoMatch { line: 1, col: 3, end_col: 17, tag: "FIXME".to_string() });
        assert_eq!(hits[2], TodoMatch { line: 3, col: 3, end_col: 8, tag: "NOTE".to_string() });
    }
}
