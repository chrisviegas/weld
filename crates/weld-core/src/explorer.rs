use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::process::Command;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DirEntryItem {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub is_symlink: bool,
    pub is_hidden: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct GitStatusMap {
    /// Relative path -> compact status code ("M", "A", "D", "?", "R", "U")
    pub entries: HashMap<String, String>,
}

/// Fast native directory listing: directories first, then case-insensitive alphabetical order.
pub fn list_dir(dir: &Path, show_hidden: bool) -> Result<Vec<DirEntryItem>, String> {
    let rd = fs::read_dir(dir).map_err(|e| format!("read_dir {}: {e}", dir.display()))?;
    let mut items = Vec::new();

    for entry in rd {
        let Ok(entry) = entry else { continue };
        let name = entry.file_name().to_string_lossy().into_owned();
        if name == ".git" {
            continue;
        }
        let is_hidden = name.starts_with('.');
        if is_hidden && !show_hidden {
            continue;
        }
        let path = entry.path();
        let sym_meta = fs::symlink_metadata(&path);
        let is_symlink = sym_meta
            .as_ref()
            .map(|m| m.file_type().is_symlink())
            .unwrap_or(false);
        let is_dir = if is_symlink {
            fs::metadata(&path).map(|m| m.is_dir()).unwrap_or(false)
        } else {
            sym_meta.map(|m| m.is_dir()).unwrap_or(false)
        };

        items.push(DirEntryItem {
            name,
            path: path.to_string_lossy().into_owned(),
            is_dir,
            is_symlink,
            is_hidden,
        });
    }

    items.sort_by(|a, b| {
        b.is_dir
            .cmp(&a.is_dir)
            .then_with(|| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()))
            .then_with(|| a.name.cmp(&b.name))
    });

    Ok(items)
}

fn status_priority(code: &str) -> u8 {
    match code {
        "U" => 6,
        "D" => 5,
        "M" => 4,
        "R" => 3,
        "A" => 2,
        "?" => 1,
        _ => 0,
    }
}

fn classify_porcelain(x: u8, y: u8) -> Option<&'static str> {
    if x == b'?' && y == b'?' {
        return Some("?");
    }
    if x == b'!' && y == b'!' {
        return None;
    }
    if x == b'U' || y == b'U' || (x == b'A' && y == b'A') || (x == b'D' && y == b'D') {
        return Some("U");
    }
    if y == b'D' || x == b'D' {
        return Some("D");
    }
    if y == b'M' || x == b'M' {
        return Some("M");
    }
    if x == b'R' || x == b'C' {
        return Some("R");
    }
    if x == b'A' {
        return Some("A");
    }
    None
}

/// Run `git status --porcelain=v1 -uall -z` off the editor main loop and propagate dirty badges to parent dirs.
pub fn git_status_tree(root: &Path) -> GitStatusMap {
    let mut entries: HashMap<String, String> = HashMap::new();
    let output = Command::new("git")
        .arg("-C")
        .arg(root)
        .args(["status", "--porcelain=v1", "-uall", "-z"])
        .output();

    let Ok(output) = output else {
        return GitStatusMap { entries };
    };
    if !output.status.success() {
        return GitStatusMap { entries };
    }

    let mut records = output.stdout.split(|&b| b == 0);
    while let Some(rec) = records.next() {
        if rec.len() < 4 {
            continue;
        }
        let x = rec[0];
        let y = rec[1];
        let path_bytes = &rec[3..];
        let rel = String::from_utf8_lossy(path_bytes).into_owned();
        // Renames/copies emit a second NUL-terminated original path record; consume it.
        if x == b'R' || x == b'C' {
            let _ = records.next();
        }
        let Some(code) = classify_porcelain(x, y) else {
            continue;
        };

        entries.insert(rel.clone(), code.to_string());

        // Propagate highest-priority dirty status up to every parent directory.
        let mut cur = rel.as_str();
        let mut seen = HashSet::new();
        while let Some(slash) = cur.rfind('/') {
            let parent = &cur[..slash];
            if parent.is_empty() || !seen.insert(parent) {
                break;
            }
            let replace = entries
                .get(parent)
                .map(|existing| status_priority(code) > status_priority(existing))
                .unwrap_or(true);
            if replace {
                entries.insert(parent.to_string(), code.to_string());
            }
            cur = parent;
        }
    }

    GitStatusMap { entries }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn list_dir_sorts_dirs_first_and_filters_hidden() {
        let dir = tempdir().unwrap();
        fs::create_dir(dir.path().join("zeta")).unwrap();
        fs::create_dir(dir.path().join("Alpha")).unwrap();
        fs::write(dir.path().join("b.lua"), "").unwrap();
        fs::write(dir.path().join("a.lua"), "").unwrap();
        fs::write(dir.path().join(".env"), "").unwrap();

        let visible = list_dir(dir.path(), false).unwrap();
        let names: Vec<&str> = visible.iter().map(|i| i.name.as_str()).collect();
        assert_eq!(names, vec!["Alpha", "zeta", "a.lua", "b.lua"]);

        let with_hidden = list_dir(dir.path(), true).unwrap();
        assert!(with_hidden.iter().any(|i| i.name == ".env" && i.is_hidden));
    }
}
