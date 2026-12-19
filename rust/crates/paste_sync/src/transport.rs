use anyhow::Result;

#[derive(Debug, Clone)]
pub struct RemoteEntry {
    pub name: String,
    pub rel_path: String,
    pub is_dir: bool,
    pub size: u64,
}

/// Abstract remote storage contract shared by Google Drive REST v3 (`drive.file`)
/// and local/mounted folder synchronization (`LocalDirTransport`).
///
/// CRDT op-logs, compacted snapshots, and SHA-256 content-addressed blobs are ALWAYS
/// uploaded via `put_immutable_file` (append-only, zero overwrite races across devices).
pub trait SyncTransport: Send + Sync {
    /// List immediate children (files and subdirectories) of `rel_dir` (empty `""` for root).
    fn list_entries(&self, rel_dir: &str) -> Result<Vec<RemoteEntry>>;

    /// Read full bytes of `rel_path`, returning `Ok(None)` if not found remotely.
    fn read_file(&self, rel_path: &str) -> Result<Option<Vec<u8>>>;

    /// Upload an immutable file if not already present remotely.
    /// Returns `Ok(true)` if newly created, `Ok(false)` if it already existed.
    fn put_immutable_file(&self, rel_path: &str, bytes: &[u8], mime: &str) -> Result<bool>;

    /// Create or replace a human-readable mutable file (`manifest.json`, `exports/*`).
    fn upsert_mutable_file(&self, rel_path: &str, bytes: &[u8], mime: &str) -> Result<()>;

    /// Delete a remote file (used exclusively during snapshot compaction cleanup).
    fn delete_file(&self, rel_path: &str) -> Result<()>;

    /// Reversible removal only. Never fall back to permanent deletion.
    fn trash_attachment(&self, _rel_path: &str) -> Result<bool> {
        anyhow::bail!("此同步方式不支持将附件移入回收站")
    }

    /// Check whether remote state changed since `prev_cursor` (O(1) on Google Drive via
    /// `changes.list(pageToken)`), returning `(has_changes, next_cursor)`.
    fn poll_changes_cursor(&self, prev_cursor: Option<&str>) -> Result<(bool, Option<String>)>;
}

use crate::config::SyncReport;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};

#[derive(Default)]
struct Traffic {
    files: AtomicUsize,
    bytes: AtomicU64,
}

impl Traffic {
    fn add(&self, bytes: &[u8]) {
        self.files.fetch_add(1, Ordering::Relaxed);
        self.bytes.fetch_add(bytes.len() as u64, Ordering::Relaxed);
    }
}

/// Measure at the file boundary, so a failed request or an existing immutable
/// file is never reported as a successful upload. No payloads are retained.
pub(crate) struct Metered<'a> {
    inner: &'a dyn SyncTransport,
    up: Traffic,
    down: Traffic,
}

impl<'a> Metered<'a> {
    pub fn new(inner: &'a dyn SyncTransport) -> Self {
        Self {
            inner,
            up: Traffic::default(),
            down: Traffic::default(),
        }
    }

    pub fn record(&self, report: &mut SyncReport) {
        report.uploaded_bytes = self.up.bytes.load(Ordering::Relaxed);
        report.downloaded_bytes = self.down.bytes.load(Ordering::Relaxed);
        report.files_uploaded = self.up.files.load(Ordering::Relaxed);
        report.files_downloaded = self.down.files.load(Ordering::Relaxed);
    }
}

impl SyncTransport for Metered<'_> {
    fn list_entries(&self, dir: &str) -> Result<Vec<RemoteEntry>> {
        self.inner.list_entries(dir)
    }

    fn read_file(&self, path: &str) -> Result<Option<Vec<u8>>> {
        let bytes = self.inner.read_file(path)?;
        if let Some(data) = &bytes {
            self.down.add(data);
        }
        Ok(bytes)
    }

    fn put_immutable_file(&self, path: &str, bytes: &[u8], mime: &str) -> Result<bool> {
        let created = self.inner.put_immutable_file(path, bytes, mime)?;
        if created {
            self.up.add(bytes);
        }
        Ok(created)
    }

    fn upsert_mutable_file(&self, path: &str, bytes: &[u8], mime: &str) -> Result<()> {
        self.inner.upsert_mutable_file(path, bytes, mime)?;
        self.up.add(bytes);
        Ok(())
    }

    fn delete_file(&self, path: &str) -> Result<()> {
        self.inner.delete_file(path)
    }
    fn trash_attachment(&self, path: &str) -> Result<bool> {
        self.inner.trash_attachment(path)
    }
    fn poll_changes_cursor(&self, cursor: Option<&str>) -> Result<(bool, Option<String>)> {
        self.inner.poll_changes_cursor(cursor)
    }
}
