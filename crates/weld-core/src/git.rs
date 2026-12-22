use std::fs;
use std::path::{Path, PathBuf};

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
    } else if !line.is_empty() {
        let short: String = line.chars().take(8).collect();
        Some(short)
    } else {
        None
    }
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
}
