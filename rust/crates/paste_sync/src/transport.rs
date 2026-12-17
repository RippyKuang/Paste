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

    /// Check whether remote state changed since `prev_cursor` (O(1) on Google Drive via
    /// `changes.list(pageToken)`), returning `(has_changes, next_cursor)`.
    fn poll_changes_cursor(&self, prev_cursor: Option<&str>) -> Result<(bool, Option<String>)>;
}
