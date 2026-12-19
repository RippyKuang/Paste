use anyhow::{Context, Result, anyhow};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};

/// Content-addressed immutable storage for PDFs and images.
/// Each distinct PDF has its own local directory, independent of collections.
#[derive(Debug, Clone)]
pub struct BlobStore {
    root: PathBuf,
}

impl BlobStore {
    pub fn open(vault_root: impl AsRef<Path>) -> Result<Self> {
        let root = vault_root.as_ref().join("blobs");
        let pdfs = root.join("pdf");
        fs::create_dir_all(&pdfs)?;
        fs::create_dir_all(root.join("img"))?;
        migrate_flat_pdfs(&pdfs);
        Ok(Self { root })
    }

    pub fn sha256_hex(bytes: &[u8]) -> String {
        let mut hasher = Sha256::new();
        hasher.update(bytes);
        hex::encode(hasher.finalize())
    }

    pub fn put_pdf(&self, bytes: &[u8]) -> Result<(String, PathBuf)> {
        let hash = Self::sha256_hex(bytes);
        let dest = self.pdf_path(&hash);
        if !dest.is_file() {
            ensure_pdf_dir(&self.root.join("pdf").join(&hash))?;
            write_atomic(&dest, bytes)?;
        }
        Ok((hash, dest))
    }

    pub fn put_pdf_file(&self, src_path: impl AsRef<Path>) -> Result<(String, PathBuf)> {
        let bytes = fs::read(src_path.as_ref())
            .with_context(|| format!("failed to read pdf: {}", src_path.as_ref().display()))?;
        self.put_pdf(&bytes)
    }

    pub fn put_image(&self, bytes: &[u8], ext: &str) -> Result<(String, String, PathBuf)> {
        let norm_ext = normalize_image_ext(ext);
        let hash = Self::sha256_hex(bytes);
        let dest = self.image_path(&hash, &norm_ext);
        if !dest.exists() {
            write_atomic(&dest, bytes)?;
        }
        Ok((hash, norm_ext, dest))
    }

    pub fn pdf_path(&self, sha256: &str) -> PathBuf {
        if !is_pdf_key(sha256) {
            return PathBuf::new();
        }
        let root = self.root.join("pdf");
        let name = format!("{sha256}.pdf");
        let path = root.join(sha256).join(&name);
        // A locked file (e.g. open in another Windows reader) may still be
        // in the old location until the next time the vault is opened.
        if !path.is_file() {
            let old = root.join(name);
            if old.is_file() {
                return old;
            }
        }
        path
    }

    /// The sync protocol still addresses PDFs by their original file names.
    /// Check just the expected file in each attachment directory. Never upload
    /// unrelated files left there by a file manager or an external reader.
    pub(crate) fn local_pdfs(&self) -> Result<HashMap<String, PathBuf>> {
        let mut files = HashMap::new();
        for entry in fs::read_dir(self.root.join("pdf"))? {
            let entry = entry?;
            let Some(name) = entry.file_name().to_str().map(str::to_owned) else {
                continue;
            };
            let kind = entry.file_type()?;
            if kind.is_dir() && is_pdf_key(&name) {
                let name = format!("{name}.pdf");
                let path = entry.path().join(&name);
                match path.symlink_metadata() {
                    Ok(meta) if meta.is_file() => {
                        files.insert(name, path);
                    }
                    Err(err) if err.kind() != ErrorKind::NotFound => return Err(err.into()),
                    _ => {}
                }
            } else if kind.is_file() && name.strip_suffix(".pdf").is_some_and(is_pdf_key) {
                files.entry(name).or_insert_with(|| entry.path());
            }
        }
        Ok(files)
    }

    pub fn image_path(&self, sha256: &str, ext: &str) -> PathBuf {
        let norm_ext = normalize_image_ext(ext);
        self.root.join("img").join(format!("{sha256}.{norm_ext}"))
    }

    pub fn has_pdf(&self, sha256: &str) -> bool {
        self.pdf_path(sha256).is_file()
    }

    pub fn has_image(&self, sha256: &str, ext: &str) -> bool {
        self.image_path(sha256, ext).exists()
    }
}

fn is_pdf_key(key: &str) -> bool {
    key.len() == 64
        && key
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn ensure_pdf_dir(dir: &Path) -> std::io::Result<()> {
    match fs::create_dir(dir) {
        Err(e) if e.kind() == ErrorKind::AlreadyExists && dir.symlink_metadata()?.is_dir() => {
            Ok(())
        }
        other => other,
    }
}

/// Move old blobs in place, without reading their contents or rewriting the
/// catalog. A failed or interrupted move is safe to retry on the next open.
fn migrate_flat_pdfs(root: &Path) {
    let Ok(entries) = fs::read_dir(root) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(key) = name.to_str().and_then(|s| s.strip_suffix(".pdf")) else {
            continue;
        };
        if !is_pdf_key(key) || !entry.file_type().is_ok_and(|t| t.is_file()) {
            continue;
        }
        let dir = root.join(key);
        let dest = dir.join(name);
        if ensure_pdf_dir(&dir).is_ok()
            && dest
                .symlink_metadata()
                .is_err_and(|e| e.kind() == ErrorKind::NotFound)
        {
            let _ = fs::rename(entry.path(), dest);
        }
    }
}

fn normalize_image_ext(ext: &str) -> String {
    let cleaned: String = ext
        .trim_start_matches('.')
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .collect::<String>()
        .to_ascii_lowercase();
    match cleaned.as_str() {
        "jpeg" => "jpg".into(),
        "png" | "jpg" | "webp" | "gif" | "svg" => cleaned,
        _ => "png".into(),
    }
}

fn write_atomic(dest: &Path, bytes: &[u8]) -> Result<()> {
    let parent = dest
        .parent()
        .ok_or_else(|| anyhow!("invalid destination path"))?;
    let tmp = parent.join(format!(".tmp_{}", uuid::Uuid::new_v4()));
    fs::write(&tmp, bytes)?;
    fs::rename(&tmp, dest)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn one_directory_per_distinct_pdf() -> Result<()> {
        let tmp = tempdir()?;
        let store = BlobStore::open(tmp.path())?;
        let first = store.put_pdf(b"first paper")?;
        let second = store.put_pdf(b"second paper")?;
        assert_eq!(first, store.put_pdf(b"first paper")?);
        assert_ne!(first.1.parent(), second.1.parent());
        for (hash, path) in [first, second] {
            let dir = tmp.path().join("blobs/pdf").join(&hash);
            assert_eq!(path, dir.join(format!("{hash}.pdf")));
            assert_eq!(fs::read_dir(dir)?.count(), 1);
        }
        Ok(())
    }

    #[test]
    fn mixed_layout_recovers_from_interruption_without_overwriting_files() -> Result<()> {
        let tmp = tempdir()?;
        let root = tmp.path().join("blobs/pdf");
        fs::create_dir_all(&root)?;
        let hash = BlobStore::sha256_hex(b"old");
        let old = root.join(format!("{hash}.pdf"));
        fs::write(&old, b"old")?;
        let dir = root.join(&hash);
        fs::write(&dir, b"blocked")?;
        fs::write(root.join("unrelated.pdf"), b"ignored")?;

        let store = BlobStore::open(tmp.path())?;
        assert_eq!(store.pdf_path(&hash), old);
        assert_eq!(store.local_pdfs()?.into_values().next().unwrap(), old);
        assert_eq!(fs::read(&dir)?, b"blocked");
        fs::remove_file(&dir)?;
        fs::create_dir(&dir)?; // Interrupted after mkdir, before rename.
        let store = BlobStore::open(tmp.path())?;
        let new = store.pdf_path(&hash);
        assert_eq!(new.parent(), Some(dir.as_path()));
        assert_eq!(fs::read(&new)?, b"old");
        assert!(!old.exists());
        fs::write(&old, b"conflict")?;
        fs::write(dir.join("notes.pdf"), b"private")?;
        let store = BlobStore::open(tmp.path())?;
        assert_eq!(fs::read(&old)?, b"conflict");
        assert_eq!(fs::read(store.pdf_path(&hash))?, b"old");
        assert_eq!(
            store.local_pdfs()?,
            HashMap::from([(format!("{hash}.pdf"), new)])
        );
        assert!(!store.has_pdf("../other"));
        Ok(())
    }
}
