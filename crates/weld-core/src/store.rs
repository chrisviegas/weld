use std::fs;
use std::io::Write;
use std::os::unix::fs::MetadataExt;
use std::path::Path;

use tempfile::NamedTempFile;

/// Atomically write UTF-8 content (e.g., JSON state for Harpoon/sessions) via tempfile + persist.
pub fn write_atomic(path: &Path, content: &str) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)
            .map_err(|e| format!("create_dir_all {}: {e}", parent.display()))?;
    }
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    let mut tmp =
        NamedTempFile::new_in(parent).map_err(|e| format!("tempfile create failed: {e}"))?;
    tmp.write_all(content.as_bytes())
        .map_err(|e| format!("tempfile write failed: {e}"))?;
    tmp.as_file()
        .sync_all()
        .map_err(|e| format!("tempfile sync failed: {e}"))?;
    tmp.persist(path)
        .map_err(|e| format!("atomic persist {}: {}", path.display(), e.error))?;
    Ok(())
}

/// Replace the contents of an existing file, atomically where that keeps its identity: a rename
/// would detach hard links and change the owner, so those are written in place.
pub fn overwrite(path: &Path, content: &[u8]) -> Result<(), String> {
    let write = || -> std::io::Result<()> {
        let path = fs::canonicalize(path)?;
        // A rename would also get around a read-only file.
        let meta = fs::OpenOptions::new().write(true).open(&path)?.metadata()?;
        let parent = path.parent().unwrap_or_else(|| Path::new("/"));
        if let (1, Ok(mut tmp)) = (meta.nlink(), NamedTempFile::new_in(parent)) {
            let owner = tmp.as_file().metadata()?;
            if (owner.uid(), owner.gid()) == (meta.uid(), meta.gid()) {
                tmp.write_all(content)?;
                tmp.as_file().set_permissions(meta.permissions())?;
                tmp.persist(&path)?;
                return Ok(());
            }
        }
        fs::write(&path, content)
    };
    write().map_err(|e| e.to_string())
}

/// Read UTF-8 file if present, returning `Ok(None)` when the file does not exist.
pub fn read_optional(path: &Path) -> Result<Option<String>, String> {
    match fs::read_to_string(path) {
        Ok(s) => Ok(Some(s)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(format!("read {}: {e}", path.display())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn atomic_roundtrip() {
        let dir = tempdir().unwrap();
        let target = dir.path().join("nested").join("harpoon.json");
        assert_eq!(read_optional(&target).unwrap(), None);
        write_atomic(&target, r#"{"files":["a.lua"]}"#).unwrap();
        assert_eq!(
            read_optional(&target).unwrap().as_deref(),
            Some(r#"{"files":["a.lua"]}"#)
        );
    }

    #[test]
    fn overwrite_keeps_mode_links_and_readonly_files() {
        use std::os::unix::fs::{PermissionsExt, symlink};
        let dir = tempdir().unwrap();
        let file = dir.path().join("run.sh");
        fs::write(&file, "old").unwrap();
        fs::set_permissions(&file, fs::Permissions::from_mode(0o755)).unwrap();
        symlink(&file, dir.path().join("link")).unwrap();
        overwrite(&dir.path().join("link"), b"new").unwrap();
        assert_eq!(fs::read_to_string(&file).unwrap(), "new");
        assert_eq!(fs::metadata(&file).unwrap().permissions().mode() & 0o777, 0o755);
        assert!(fs::symlink_metadata(dir.path().join("link")).unwrap().is_symlink());

        fs::hard_link(&file, dir.path().join("hard")).unwrap();
        overwrite(&file, b"both").unwrap();
        assert_eq!(fs::read_to_string(dir.path().join("hard")).unwrap(), "both");

        fs::set_permissions(&file, fs::Permissions::from_mode(0o444)).unwrap();
        assert!(overwrite(&file, b"no").is_err());
        assert_eq!(fs::read_to_string(&file).unwrap(), "both");
    }
}
