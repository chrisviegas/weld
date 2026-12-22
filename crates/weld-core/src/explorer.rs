use std::collections::HashMap;
use std::ffi::OsStr;
use std::fs;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::UNIX_EPOCH;

use grep_matcher::Matcher;
use grep_regex::RegexMatcherBuilder;
use ignore::WalkBuilder;
use ignore::gitignore::{Gitignore, GitignoreBuilder};

/// Names and paths are raw bytes: Linux file names are not guaranteed to be UTF-8 and a lossy
/// copy would no longer point at the file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DirEntryItem {
    pub name: Vec<u8>,
    pub path: Vec<u8>,
    pub is_dir: bool,
    pub link_to: Option<Vec<u8>>,
    pub size: u64,
    pub mtime: i64,
    pub birthtime: i64,
    /// Matched by `.ignore`/`.neotreeignore`: `Some(false)` means explicitly whitelisted.
    pub ignored: Option<bool>,
    pub gitignored: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct GitStatusMap {
    pub root: Vec<u8>,
    pub git_dir: Vec<u8>,
    /// Absolute path -> porcelain v2 `XY` code, `?` (untracked) or `!` (ignored).
    pub entries: HashMap<Vec<u8>, String>,
    /// Absolute parent directory -> highest-priority single status letter below it.
    pub parents: HashMap<Vec<u8>, String>,
}

fn matcher_for(file: PathBuf, root: &Path) -> Option<Gitignore> {
    if !file.is_file() {
        return None;
    }
    let mut builder = GitignoreBuilder::new(root);
    builder.add(file);
    builder.build().ok()
}

/// Ignore files applying to `dir`, nearest first. `.gitignore` lookup stops at the repository root.
fn ignore_matchers(dir: &Path) -> (Vec<Gitignore>, Vec<Gitignore>) {
    let (mut custom, mut git) = (Vec::new(), Vec::new());
    let repo = dir.ancestors().find(|d| d.join(".git").exists());
    for ancestor in dir.ancestors() {
        for name in [".neotreeignore", ".ignore"] {
            custom.extend(matcher_for(ancestor.join(name), ancestor));
        }
        if repo.is_some_and(|r| ancestor.starts_with(r)) {
            git.extend(matcher_for(ancestor.join(".gitignore"), ancestor));
        }
    }
    if let Some(repo) = repo {
        git.extend(matcher_for(repo.join(".git/info/exclude"), repo));
        let (global, _) = GitignoreBuilder::new(repo).build_global();
        git.push(global);
    }
    (custom, git)
}

fn first_match(matchers: &[Gitignore], path: &Path, is_dir: bool) -> Option<bool> {
    matchers.iter().find_map(|m| match m.matched(path, is_dir) {
        ignore::Match::None => None,
        ignore::Match::Ignore(_) => Some(true),
        ignore::Match::Whitelist(_) => Some(false),
    })
}

/// Directory listing with the metadata the explorer renders, directories first, byte order.
pub fn list_dir(dir: &Path) -> Result<Vec<DirEntryItem>, String> {
    let rd = fs::read_dir(dir).map_err(|e| format!("read_dir {}: {e}", dir.display()))?;
    let (custom, git) = ignore_matchers(dir);
    let mut items = Vec::new();

    for entry in rd.flatten() {
        let path = entry.path();
        let Ok(link_meta) = fs::symlink_metadata(&path) else { continue };
        let link_to = link_meta
            .file_type()
            .is_symlink()
            .then(|| fs::read_link(&path).ok())
            .flatten()
            .map(|p| p.into_os_string().into_vec());
        let meta = fs::metadata(&path).unwrap_or(link_meta);
        let secs = |t: std::io::Result<std::time::SystemTime>| {
            t.ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map_or(0, |d| d.as_secs() as i64)
        };
        items.push(DirEntryItem {
            name: entry.file_name().into_vec(),
            is_dir: meta.is_dir(),
            link_to,
            size: meta.len(),
            mtime: secs(meta.modified()),
            birthtime: secs(meta.created()),
            ignored: first_match(&custom, &path, meta.is_dir()),
            gitignored: first_match(&git, &path, meta.is_dir()) == Some(true),
            path: path.into_os_string().into_vec(),
        });
    }

    items.sort_by(|a, b| b.is_dir.cmp(&a.is_dir).then_with(|| a.name.cmp(&b.name)));
    Ok(items)
}

const STATUS_PRIORITY: &[u8] = b"U?MADTRC.";

fn git(dir: &Path, args: &[&str]) -> Option<Vec<u8>> {
    let output = Command::new("git")
        .arg("-C")
        .arg(dir)
        // Without --no-optional-locks `git status` rewrites the index and retriggers our own watcher.
        .args(["--no-optional-locks", "-c", "core.quotepath=off"])
        .args(args)
        .output()
        .ok()?;
    output.status.success().then_some(output.stdout)
}

/// `git status` for the worktree containing `path`; `None` outside a worktree. What changed between `base` and
/// HEAD fills in the paths without a status of their own.
pub fn git_status_tree(path: &Path, untracked_all: bool, base: Option<&str>) -> Option<GitStatusMap> {
    let info = git(path, &["rev-parse", "--absolute-git-dir", "--show-toplevel"])?;
    let mut lines = info.split(|&b| b == b'\n');
    let git_dir = lines.next()?.to_vec();
    let root = lines.next().filter(|l| !l.is_empty())?.to_vec();
    let untracked = if untracked_all { "--untracked-files=all" } else { "--untracked-files=normal" };
    let dir = Path::new(OsStr::from_bytes(&root));
    let out = git(
        dir,
        &["status", "--porcelain=v2", "-z", "--ignored=traditional", untracked],
    )?;
    let (mut entries, mut parents) = bubble(&root, parse_status(&out));
    if let Some(out) = base.and_then(|base| git(dir, &["diff", "--name-status", "-z", base, "HEAD", "--"])) {
        let (changed, above) = bubble(&root, parse_name_status(&out));
        for (path, code) in changed {
            if !parents.contains_key(&path) {
                entries.entry(path).or_insert(code);
            }
        }
        for (path, code) in above {
            if !entries.contains_key(&path) {
                parents.entry(path).or_insert(code);
            }
        }
    }
    Some(GitStatusMap { root, git_dir, entries, parents })
}

type StatusMap = HashMap<Vec<u8>, String>;

/// `(relative path, code)` of every record.
type Records<'a> = Vec<(&'a [u8], Vec<u8>)>;

fn parse_status(out: &[u8]) -> Records<'_> {
    let mut found = Vec::new();
    let mut records = out.split(|&b| b == 0);
    while let Some(rec) = records.next() {
        // Path position is counted in space-separated fields (see git-status "Porcelain Format Version 2").
        let (fields, code) = match rec.first() {
            Some(b'1') => (9, rec.get(2..4)),
            Some(b'2') => {
                records.next();
                (10, rec.get(2..4))
            }
            Some(b'u') => (11, rec.get(2..4)),
            Some(b'?') | Some(b'!') => (2, rec.get(..1)),
            _ => continue,
        };
        if let (Some(rel), Some(code)) = (rec.splitn(fields, |&b| b == b' ').nth(fields - 1), code) {
            found.push((rel, code.to_vec()));
        }
    }
    found
}

/// `git diff --name-status -z`: a letter (renames and copies with a score and the old path first), then the path.
fn parse_name_status(out: &[u8]) -> Records<'_> {
    let mut found = Vec::new();
    let mut fields = out.split(|&b| b == 0);
    while let (Some(code), Some(mut path)) = (fields.next(), fields.next()) {
        let Some(&letter) = code.first() else { break };
        if letter == b'R' || letter == b'C' {
            let Some(new) = fields.next() else { break };
            path = new;
        }
        found.push((path, vec![letter, b'.']));
    }
    found
}

/// Statuses by absolute path, and the most important one below each directory.
fn bubble(root: &[u8], records: Records<'_>) -> (StatusMap, StatusMap) {
    let mut entries = StatusMap::new();
    let mut best: HashMap<Vec<u8>, usize> = HashMap::new();
    for (rel, code) in records {
        let rel = rel.strip_suffix(b"/").unwrap_or(rel);
        let mut abs = root.to_vec();
        if !abs.ends_with(b"/") {
            abs.push(b'/');
        }
        abs.extend_from_slice(rel);

        if code != b"!" {
            let prio = code
                .iter()
                .filter_map(|c| STATUS_PRIORITY.iter().position(|p| p == c))
                .min()
                .unwrap_or(STATUS_PRIORITY.len() - 1);
            let mut cur = abs.as_slice();
            while let Some(slash) = cur.iter().rposition(|&b| b == b'/') {
                cur = &cur[..slash];
                if cur.len() <= root.len() {
                    break;
                }
                match best.get_mut(cur) {
                    Some(existing) if *existing <= prio => break,
                    Some(existing) => *existing = prio,
                    None => {
                        best.insert(cur.to_vec(), prio);
                    }
                }
            }
        }
        entries.insert(abs, String::from_utf8_lossy(&code).into_owned());
    }
    let parents = best
        .into_iter()
        .map(|(path, prio)| (path, (STATUS_PRIORITY[prio] as char).to_string()))
        .collect();
    (entries, parents)
}

#[derive(Debug, Clone, Default)]
pub struct TreeFindOptions {
    pub root: PathBuf,
    pub term: String,
    pub dirs_only: bool,
    /// Also search dotfiles and git-ignored files.
    pub show_all: bool,
    /// Rank by fuzzy score over the relative path instead of matching the file name.
    pub fuzzy: bool,
    pub limit: usize,
}

/// The fzy score of `needle` in `haystack`, as in neo-tree: `None` when it is not a subsequence.
fn fzy_score(needle: &[u8], haystack: &[u8]) -> Option<f64> {
    const MAX_LENGTH: usize = 1024;
    if needle.is_empty() || haystack.is_empty() || needle.len() > MAX_LENGTH || haystack.len() > MAX_LENGTH {
        return None;
    } else if needle.len() == haystack.len() {
        return Some(f64::INFINITY);
    }
    let bonus = |j: usize| match (j.checked_sub(1).map_or(b'/', |p| haystack[p]), haystack[j]) {
        (b'/' | b'\\', _) => 0.9,
        (b'-' | b'_' | b' ', _) => 0.8,
        (b'.', _) => 0.6,
        (last, this) if last.is_ascii_lowercase() && this.is_ascii_uppercase() => 0.7,
        _ => 0.0,
    };
    // Best score with needle[i] matched exactly at j, and at or before j.
    let mut ends = vec![f64::NEG_INFINITY; haystack.len()];
    let mut totals = ends.clone();
    for (i, wanted) in needle.iter().enumerate() {
        let gap = if i + 1 == needle.len() { -0.005 } else { -0.01 };
        let mut best = f64::NEG_INFINITY;
        let (mut last_end, mut last_total) = (f64::NEG_INFINITY, f64::NEG_INFINITY);
        for j in 0..haystack.len() {
            let score = if !wanted.eq_ignore_ascii_case(&haystack[j]) {
                f64::NEG_INFINITY
            } else if i == 0 {
                j as f64 * -0.005 + bonus(j)
            } else {
                (last_total + bonus(j)).max(last_end + 1.0)
            };
            best = score.max(best + gap);
            last_end = std::mem::replace(&mut ends[j], score);
            last_total = std::mem::replace(&mut totals[j], best);
        }
    }
    totals.last().copied().filter(|score| *score > f64::NEG_INFINITY)
}

/// Find paths for the explorer filter. Returns `(path, is_dir, score)`.
pub fn tree_find(
    opts: &TreeFindOptions,
    cancel: &AtomicBool,
) -> Result<Vec<(Vec<u8>, bool, f64)>, String> {
    let has_upper = opts.term.chars().any(char::is_uppercase);
    let glob = opts.term.contains(['*', '?', '[', ']', '{', '}', '\\']);
    let glob = if glob && !opts.fuzzy {
        let globbed = format!("*{}*", opts.term.trim_matches('*'));
        Some(
            globset::GlobBuilder::new(&globbed)
                .case_insensitive(!has_upper)
                .build()
                .map_err(|e| e.to_string())?
                .compile_matcher(),
        )
    } else {
        None
    };
    let needle = if has_upper { opts.term.clone() } else { opts.term.to_lowercase() };
    let terms: Vec<_> = opts.term.split_whitespace().collect();
    // neo-tree only scores what fd finds with this pattern on the absolute path: the distinct characters of the
    // term, in order and not escaped.
    let mut candidates = String::from(".*");
    let mut seen = Vec::new();
    for c in terms.iter().flat_map(|term| term.chars()) {
        if !seen.contains(&c) {
            seen.push(c);
            candidates.extend([c, '.', '*']);
        }
    }
    let Ok(candidates) = RegexMatcherBuilder::new().case_smart(true).build(&candidates) else {
        return Ok(Vec::new());
    };
    let mut found = Vec::new();

    let walker = WalkBuilder::new(&opts.root)
        .standard_filters(!opts.show_all)
        .hidden(!opts.show_all)
        .add_custom_ignore_filename(".neotreeignore")
        .filter_entry(|e| e.file_name() != ".git")
        .build();
    for entry in walker.flatten().filter(|e| e.depth() > 0) {
        if cancel.load(Ordering::Relaxed) {
            break;
        }
        let kind = entry.file_type();
        let is_dir = kind.is_some_and(|t| t.is_dir());
        if if opts.dirs_only { !is_dir } else { opts.fuzzy && !kind.is_some_and(|t| t.is_file()) } {
            continue;
        }
        let score = if opts.fuzzy {
            let path = entry.path().as_os_str().as_bytes();
            if !candidates.is_match(path).unwrap_or(false) {
                continue;
            }
            let mut rel = b"./".to_vec();
            rel.extend_from_slice(entry.path().strip_prefix(&opts.root).unwrap_or(entry.path()).as_os_str().as_bytes());
            let scores: Option<Vec<f64>> = terms.iter().map(|term| fzy_score(term.as_bytes(), &rel)).collect();
            scores.map(|scores| scores.iter().sum()).filter(|total| *total > 0.0)
        } else if let Some(glob) = &glob {
            glob.is_match(entry.file_name()).then_some(0.0)
        } else {
            let name = entry.file_name().to_string_lossy();
            let hit = if has_upper { name.contains(&needle) } else { name.to_lowercase().contains(&needle) };
            hit.then_some(0.0)
        };
        if let Some(score) = score {
            found.push((entry.into_path().into_os_string().into_vec(), is_dir, score));
            if !opts.fuzzy && found.len() >= opts.limit {
                break;
            }
        }
    }
    found.sort_by(|a, b| b.2.total_cmp(&a.2).then_with(|| a.0.cmp(&b.0)));
    found.truncate(opts.limit);
    Ok(found)
}

/// Recursive copy preserving symlinks. Refuses to touch an existing destination.
pub fn copy_path(src: &Path, dst: &Path) -> Result<(), String> {
    if fs::symlink_metadata(dst).is_ok() {
        return Err(format!("{} already exists", dst.display()));
    }
    if dst.starts_with(src) {
        return Err(format!("cannot copy {} into itself", src.display()));
    }
    if let Some(parent) = dst.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("{}: {e}", parent.display()))?;
    }
    copy_tree(src, dst)
}

fn copy_tree(src: &Path, dst: &Path) -> Result<(), String> {
    let fail = |e: std::io::Error| format!("{} -> {}: {e}", src.display(), dst.display());
    let meta = fs::symlink_metadata(src).map_err(fail)?;
    if meta.file_type().is_symlink() {
        std::os::unix::fs::symlink(fs::read_link(src).map_err(fail)?, dst).map_err(fail)
    } else if meta.is_dir() {
        fs::create_dir(dst).map_err(fail)?;
        for entry in fs::read_dir(src).map_err(fail)? {
            let entry = entry.map_err(fail)?;
            copy_tree(&entry.path(), &dst.join(entry.file_name()))?;
        }
        fs::set_permissions(dst, meta.permissions()).map_err(fail)
    } else {
        fs::copy(src, dst).map(|_| ()).map_err(fail)
    }
}

/// Remove a file, symlink (never its target) or directory tree.
pub fn remove_path(path: &Path) -> Result<(), String> {
    let meta = fs::symlink_metadata(path).map_err(|e| format!("{}: {e}", path.display()))?;
    if meta.is_dir() {
        fs::remove_dir_all(path)
    } else {
        fs::remove_file(path)
    }
    .map_err(|e| format!("{}: {e}", path.display()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    fn names(items: &[DirEntryItem]) -> Vec<String> {
        items.iter().map(|i| String::from_utf8_lossy(&i.name).into_owned()).collect()
    }

    #[test]
    fn list_dir_sorts_dirs_first_and_flags_ignored() {
        let dir = tempdir().unwrap();
        fs::create_dir(dir.path().join(".git")).unwrap();
        fs::create_dir(dir.path().join("zeta")).unwrap();
        fs::create_dir(dir.path().join("Alpha")).unwrap();
        for f in ["b.lua", "a.log", "keep.log", "x.tmp"] {
            fs::write(dir.path().join(f), "").unwrap();
        }
        fs::write(dir.path().join(OsStr::from_bytes(b"bad\xff.txt")), "").unwrap();
        fs::write(dir.path().join(".gitignore"), "*.log\n!keep.log\n").unwrap();
        fs::write(dir.path().join(".ignore"), "*.tmp\n").unwrap();

        let items = list_dir(dir.path()).unwrap();
        assert_eq!(&names(&items)[..3], [".git", "Alpha", "zeta"]);
        let get = |n: &[u8]| items.iter().find(|i| i.name == n).unwrap();
        assert!(get(b"a.log").gitignored && !get(b"keep.log").gitignored);
        assert_eq!(get(b"x.tmp").ignored, Some(true));
        assert!(Path::new(OsStr::from_bytes(&get(b"bad\xff.txt").path)).exists());
    }

    #[test]
    fn status_v2_bubbles_highest_priority() {
        let h = "a".repeat(40);
        let out = format!(
            "1 M. N... 100644 100644 100644 {h} {h} src/a b.rs\0\
             2 R. N... 100644 100644 100644 {h} {h} R100 src/new.rs\0src/old.rs\0\
             u UU N... 1 1 1 1 {h} {h} {h} deep/x/c.rs\0? src/un/\0! target/\0"
        );
        let (entries, parents) = bubble(b"/r", parse_status(out.as_bytes()));
        let get = |p: &str| entries.get(p.as_bytes()).map(String::as_str);
        assert_eq!(get("/r/src/a b.rs"), Some("M."));
        assert_eq!(get("/r/src/new.rs"), Some("R."));
        assert_eq!(get("/r/src/old.rs"), None);
        assert_eq!(get("/r/src/un"), Some("?"));
        assert_eq!(get("/r/target"), Some("!"));
        assert_eq!(parents[&b"/r/src".to_vec()], "?");
        assert_eq!(parents[&b"/r/deep".to_vec()], "U");
        assert!(!parents.contains_key(&b"/r".to_vec()));
    }

    #[test]
    fn name_status_is_parsed() {
        let records = parse_name_status(b"M\0a.txt\0R079\0old\0dir/new\0D\0gone\0");
        let (entries, parents) = bubble(b"/r", records);
        assert_eq!(entries[&b"/r/a.txt".to_vec()], "M.");
        assert_eq!(entries[&b"/r/dir/new".to_vec()], "R.");
        assert_eq!(parents[&b"/r/dir".to_vec()], "R");
        assert_eq!(entries.len(), 3);
    }

    /// Expected values printed by neo-tree's filter_fzy.lua.
    #[test]
    fn fzy_scores_match_neo_tree() {
        for (needle, path, score) in [
            ("expl", "./lua/weld/explorer.lua", 3.805),
            ("wmd", "./lua/weld/mdpreview.lua", 2.675),
            ("RB", "./src/ReplaceBuffer.rs", 1.47),
            ("init", "./lua/weld/init.lua", 3.825),
            ("a", "./aaaa", 0.875),
            ("lw", "./long_way-to/the.end/lower", 1.555),
            ("zz", "./fizz/buzz", 0.955),
        ] {
            assert!((fzy_score(needle.as_bytes(), path.as_bytes()).unwrap() - score).abs() < 1e-9, "{needle} {path}");
        }
        assert_eq!(fzy_score(b"ba", b"./ab"), None);
        assert_eq!(fzy_score(b"./A", b"./b"), Some(f64::INFINITY));
    }

    #[test]
    fn find_copy_and_remove() {
        let dir = tempdir().unwrap();
        let root = dir.path();
        fs::create_dir_all(root.join("src/deep")).unwrap();
        fs::write(root.join("src/deep/Hello.txt"), "x").unwrap();
        fs::write(root.join(".hello"), "").unwrap();
        std::os::unix::fs::symlink("deep", root.join("src/link")).unwrap();
        let find = |term: &str, show_all, fuzzy| {
            let opts = TreeFindOptions { root: root.into(), term: term.into(), show_all, fuzzy, limit: 50, ..Default::default() };
            tree_find(&opts, &AtomicBool::new(false)).unwrap().len()
        };
        assert_eq!(find("hello", false, false), 1);
        assert_eq!(find("hello", true, false), 2);
        assert_eq!(find("hel*txt", false, false), 1);
        assert_eq!(find("sdhel", false, true), 1);

        copy_path(&root.join("src"), &root.join("new/dst")).unwrap();
        assert_eq!(fs::read_to_string(root.join("new/dst/deep/Hello.txt")).unwrap(), "x");
        assert!(root.join("new/dst/link").is_symlink());
        assert!(copy_path(&root.join("src"), &root.join("src/deep/again")).is_err());
        assert!(copy_path(&root.join(".hello"), &root.join("src/deep/Hello.txt")).is_err());

        remove_path(&root.join("src/link")).unwrap();
        assert!(root.join("src/deep/Hello.txt").exists());
        remove_path(&root.join("src")).unwrap();
        assert!(!root.join("src").exists());
    }
}
