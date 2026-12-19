use crate::transport::{RemoteEntry, SyncTransport};
use anyhow::{Result, anyhow};
use std::fs;
use std::path::{Component, Path, PathBuf};

/// Filesystem-backed `SyncTransport` targeting any local or mounted cloud folder
/// (Google Drive Desktop mount, rclone, Syncthing, NAS, or multi-device test dir).
/// Uses the exact same `PasteLibrary/` directory layout as `GoogleDriveTransport`.
#[derive(Debug, Clone)]
pub struct LocalDirTransport {
    root: PathBuf,
}

impl LocalDirTransport {
    pub fn new(root: impl AsRef<Path>) -> Result<Self> {
        let root = root.as_ref().to_path_buf();
        fs::create_dir_all(&root)?;
        Ok(Self { root })
    }

    fn resolve(&self, rel: &str) -> Result<PathBuf> {
        let trimmed = rel.trim().trim_matches('/');
        if trimmed.is_empty() {
            return Ok(self.root.clone());
        }
        let mut out = self.root.clone();
        for comp in Path::new(trimmed).components() {
            match comp {
                Component::Normal(seg) => out.push(seg),
                Component::CurDir => {}
                _ => return Err(anyhow!("unsafe relative sync path: {rel}")),
            }
        }
        Ok(out)
    }

    fn write_atomic(dest: &Path, bytes: &[u8]) -> Result<()> {
        if let Some(parent) = dest.parent() {
            fs::create_dir_all(parent)?;
        }
        let tmp = dest
            .parent()
            .unwrap_or_else(|| Path::new("."))
            .join(format!(".tmp_sync_{}", uuid::Uuid::new_v4()));
        fs::write(&tmp, bytes)?;
        fs::rename(&tmp, dest)?;
        Ok(())
    }
}

impl SyncTransport for LocalDirTransport {
    fn list_entries(&self, rel_dir: &str) -> Result<Vec<RemoteEntry>> {
        let dir = self.resolve(rel_dir)?;
        if !dir.is_dir() {
            return Ok(Vec::new());
        }
        let prefix = rel_dir.trim().trim_matches('/');
        let mut out = Vec::new();
        for entry in fs::read_dir(&dir)? {
            let entry = entry?;
            let path = entry.path();
            let Some(name) = path.file_name().and_then(|s| s.to_str()) else {
                continue;
            };
            if name.starts_with('.') {
                continue;
            }
            let meta = entry.metadata()?;
            let rel_path = if prefix.is_empty() {
                name.to_string()
            } else {
                format!("{prefix}/{name}")
            };
            out.push(RemoteEntry {
                name: name.to_string(),
                rel_path,
                is_dir: meta.is_dir(),
                size: if meta.is_file() { meta.len() } else { 0 },
            });
        }
        out.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(out)
    }

    fn read_file(&self, rel_path: &str) -> Result<Option<Vec<u8>>> {
        let path = self.resolve(rel_path)?;
        if !path.is_file() {
            return Ok(None);
        }
        Ok(Some(fs::read(path)?))
    }

    fn put_immutable_file(&self, rel_path: &str, bytes: &[u8], _mime: &str) -> Result<bool> {
        let path = self.resolve(rel_path)?;
        if path.is_file() {
            return Ok(false);
        }
        Self::write_atomic(&path, bytes)?;
        Ok(true)
    }

    fn upsert_mutable_file(&self, rel_path: &str, bytes: &[u8], _mime: &str) -> Result<()> {
        let path = self.resolve(rel_path)?;
        Self::write_atomic(&path, bytes)
    }

    fn delete_file(&self, rel_path: &str) -> Result<()> {
        let path = self.resolve(rel_path)?;
        if path.is_file() {
            fs::remove_file(path)?;
        }
        Ok(())
    }

    fn trash_attachment(&self, rel_path: &str) -> Result<bool> {
        anyhow::ensure!(crate::attachments::managed_path(rel_path), "附件路径无效");
        let path = self.resolve(rel_path)?;
        if !path.is_file() || path.is_symlink() {
            return Ok(false);
        }
        let trash = self.root.join(".paste-trash");
        let parent = path.parent().unwrap();
        anyhow::ensure!(
            !trash.is_symlink() && !parent.is_symlink() && !self.root.join("blobs").is_symlink(),
            "附件目录不能是符号链接"
        );
        fs::create_dir_all(&trash)?;
        let name = format!(
            "{}-{}",
            uuid::Uuid::new_v4(),
            path.file_name().unwrap().to_string_lossy()
        );
        fs::rename(&path, trash.join(name))?;
        Ok(true)
    }

    fn poll_changes_cursor(&self, _prev_cursor: Option<&str>) -> Result<(bool, Option<String>)> {
        // Local directories are fast to scan directly (<1ms)
        Ok((true, None))
    }
}
