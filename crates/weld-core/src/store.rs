use std::fs;
use std::io::Write;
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
}
