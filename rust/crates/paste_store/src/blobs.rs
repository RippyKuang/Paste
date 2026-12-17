use anyhow::{Context, Result, anyhow};
use sha2::{Digest, Sha256};
use std::fs;
use std::path::{Path, PathBuf};

/// Content-addressed immutable storage for PDFs and images.
/// Files are stored flat by SHA-256 so moving papers across collections
/// never copies or moves large binary assets.
#[derive(Debug, Clone)]
pub struct BlobStore {
    root: PathBuf,
}

impl BlobStore {
    pub fn open(vault_root: impl AsRef<Path>) -> Result<Self> {
        let root = vault_root.as_ref().join("blobs");
        fs::create_dir_all(root.join("pdf"))?;
        fs::create_dir_all(root.join("img"))?;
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
        if !dest.exists() {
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
        self.root.join("pdf").join(format!("{sha256}.pdf"))
    }

    pub fn image_path(&self, sha256: &str, ext: &str) -> PathBuf {
        let norm_ext = normalize_image_ext(ext);
        self.root.join("img").join(format!("{sha256}.{norm_ext}"))
    }

    pub fn has_pdf(&self, sha256: &str) -> bool {
        self.pdf_path(sha256).exists()
    }

    pub fn has_image(&self, sha256: &str, ext: &str) -> bool {
        self.image_path(sha256, ext).exists()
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
