use crate::{BlobCachePolicy, SyncTransport};
use anyhow::{Result, ensure};
use paste_crdt::canvas::CanvasAttachments;
use paste_model::{Item, ReadingStatus};
use paste_store::{BlobStore, PasteVault};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};
use std::path::PathBuf;

pub(crate) const CACHE_KEY: &str = "attachment_inventory";

/// Only paths created by the blob store qualify for transfer or cleanup.
/// Ignore unrelated files in a shared folder, including similarly named PDFs.
pub(crate) fn managed_path(path: &str) -> bool {
    let Some((dir, name)) = path.rsplit_once('/') else {
        return false;
    };
    let Some((sha, ext)) = name.split_once('.') else {
        return false;
    };
    sha.len() == 64
        && sha
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        && matches!(
            (dir, ext),
            ("blobs/pdf", "pdf")
                | (
                    "blobs/img",
                    "png" | "jpg" | "webp" | "gif" | "bmp" | "svg" | "avif"
                )
        )
}

fn local_path(store: &BlobStore, path: &str) -> PathBuf {
    let (sha, ext) = path.rsplit_once('/').unwrap().1.split_once('.').unwrap();
    if ext == "pdf" {
        store.pdf_path(sha)
    } else {
        store.image_path(sha, ext)
    }
}

pub(crate) fn items(vault: &PasteVault) -> Result<HashMap<String, Item>> {
    let items = vault.list_items_including_trash()?;
    Ok(items
        .into_iter()
        .map(|item| (item.id.clone(), item))
        .collect())
}

#[derive(Default)]
pub(crate) struct References {
    // All references protect a file. Any one eligible owner can request a download.
    pub paths: BTreeMap<String, bool>,
}

impl References {
    fn add(&mut self, path: String, download: bool) {
        if managed_path(&path) {
            *self.paths.entry(path).or_default() |= download;
        }
    }

    pub fn include(&mut self, item: &Item, canvas: CanvasAttachments, policy: BlobCachePolicy) {
        let active = item.starred
            || matches!(
                item.reading_status,
                ReadingStatus::Reading | ReadingStatus::Reproducing
            );
        let download = policy == BlobCachePolicy::Full
            || (policy == BlobCachePolicy::PinnedAndActive && !item.deleted && active);
        for sha in item.pdf_sha256.iter().chain(&canvas.pdfs) {
            self.add(format!("blobs/pdf/{sha}.pdf"), download);
        }
        for (sha, ext) in canvas.images {
            self.add(
                format!("blobs/img/{sha}.{ext}"),
                policy != BlobCachePolicy::OnDemand,
            );
        }
    }

    pub fn local(
        vault: &PasteVault,
        items: &HashMap<String, Item>,
        policy: BlobCachePolicy,
    ) -> Result<Self> {
        let mut refs = Self::default();
        for item in items.values() {
            refs.include(item, CanvasAttachments::default(), policy);
        }
        for id in vault.list_local_canvas_ids()? {
            if let Some(item) = items.get(&id) {
                refs.include(item, vault.canvas_attachments(&id)?, policy);
            }
        }
        Ok(refs)
    }

    pub fn upload(
        &self,
        vault: &PasteVault,
        transport: &dyn SyncTransport,
        remote: &mut Inventory,
    ) -> Result<usize> {
        let mut uploaded = 0;
        for path in self.paths.keys() {
            if remote.files.contains_key(path) {
                continue;
            }
            let local = local_path(vault.blobs(), path);
            if !local.is_file() || local.is_symlink() {
                continue;
            }
            let bytes = std::fs::read(local)?;
            ensure!(
                matches_hash(path, &bytes),
                "本地附件内容与文件名不符，已停止上传"
            );
            let mime = match path.rsplit_once('.').unwrap().1 {
                "pdf" => "application/pdf",
                "png" => "image/png",
                "jpg" => "image/jpeg",
                "webp" => "image/webp",
                "gif" => "image/gif",
                "svg" => "image/svg+xml",
                "avif" => "image/avif",
                "bmp" => "image/bmp",
                _ => "application/octet-stream",
            };
            if transport.put_immutable_file(path, &bytes, mime)? {
                uploaded += 1;
            }
            remote.files.insert(path.clone(), bytes.len() as u64);
        }
        Ok(uploaded)
    }

    pub fn download(
        &self,
        vault: &PasteVault,
        transport: &dyn SyncTransport,
        remote: Option<&Inventory>,
    ) -> Result<usize> {
        let mut downloaded = 0;
        for (path, wanted) in &self.paths {
            if !wanted
                || remote.is_some_and(|r| !r.files.contains_key(path))
                || local_path(vault.blobs(), path).is_file()
            {
                continue;
            }
            if let Some(bytes) = transport.read_file(path)? {
                ensure!(
                    matches_hash(path, &bytes),
                    "云端附件内容与文件名不符，已停止下载"
                );
                let ext = path.rsplit_once('.').unwrap().1;
                if ext == "pdf" {
                    vault.blobs().put_pdf(&bytes)?;
                } else {
                    vault.blobs().put_image(&bytes, ext)?;
                }
                downloaded += 1;
            }
        }
        Ok(downloaded)
    }
}

fn matches_hash(path: &str, bytes: &[u8]) -> bool {
    path.rsplit_once('/')
        .unwrap()
        .1
        .starts_with(&BlobStore::sha256_hex(bytes))
}

#[derive(Default, Serialize, Deserialize)]
pub(crate) struct Inventory {
    pub files: BTreeMap<String, u64>,
    pub policy: BlobCachePolicy,
}

impl Inventory {
    pub fn list(transport: &dyn SyncTransport) -> Result<Self> {
        let mut inventory = Self::default();
        for dir in ["blobs/pdf", "blobs/img"] {
            for file in transport.list_entries(dir)? {
                if !file.is_dir && managed_path(&file.rel_path) {
                    inventory.files.insert(file.rel_path, file.size);
                }
            }
        }
        Ok(inventory)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{LocalDirTransport, RemoteEntry, SyncConfig, run_sync_cycle};
    use paste_model::new_id;
    use std::sync::atomic::{AtomicUsize, Ordering};

    struct QuietDrive {
        remote: LocalDirTransport,
        listings: AtomicUsize,
    }

    impl SyncTransport for QuietDrive {
        fn list_entries(&self, dir: &str) -> Result<Vec<RemoteEntry>> {
            if dir.starts_with("blobs/") {
                self.listings.fetch_add(1, Ordering::Relaxed);
            }
            self.remote.list_entries(dir)
        }
        fn read_file(&self, path: &str) -> Result<Option<Vec<u8>>> {
            self.remote.read_file(path)
        }
        fn put_immutable_file(&self, path: &str, bytes: &[u8], mime: &str) -> Result<bool> {
            self.remote.put_immutable_file(path, bytes, mime)
        }
        fn upsert_mutable_file(&self, path: &str, bytes: &[u8], mime: &str) -> Result<()> {
            self.remote.upsert_mutable_file(path, bytes, mime)
        }
        fn delete_file(&self, path: &str) -> Result<()> {
            self.remote.delete_file(path)
        }
        fn poll_changes_cursor(&self, cursor: Option<&str>) -> Result<(bool, Option<String>)> {
            Ok((cursor.is_none(), Some("unchanged".into())))
        }
    }

    #[test]
    fn quiet_drive_reuses_file_list_but_rechecks_policy_and_missing_files() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let drive = QuietDrive {
            remote: LocalDirTransport::new(tmp.path().join("remote"))?,
            listings: AtomicUsize::new(0),
        };
        let desktop = PasteVault::open(tmp.path().join("desktop"))?;
        let (hash, _) = desktop.blobs().put_pdf(b"base")?;
        let mut paper = Item::new(new_id(), "Untitled".into());
        paper.pdf_sha256 = Some(hash.clone());
        let paper = desktop.upsert_item(paper)?;
        let cfg = SyncConfig {
            export_open_mirror: false,
            ..Default::default()
        };
        let seed = run_sync_cycle(&desktop, &drive, &cfg)?;
        assert_eq!(seed.files_uploaded, 3); // manifest, catalog, PDF
        let dir = tmp.path().join("tablet");
        let tablet = PasteVault::open(&dir)?;
        let pinned = SyncConfig {
            blob_cache_policy: BlobCachePolicy::PinnedAndActive,
            ..cfg.clone()
        };
        assert_eq!(
            run_sync_cycle(&tablet, &drive, &pinned)?.blobs_downloaded,
            0
        );
        assert!(!tablet.blobs().has_pdf(&hash));
        let count = drive.listings.load(Ordering::Relaxed);
        tablet.set_item_starred(&paper.id, true)?;
        let pull = run_sync_cycle(&tablet, &drive, &pinned)?;
        assert_eq!((pull.files_downloaded, pull.downloaded_bytes), (1, 4));
        drop(tablet);
        let tablet = PasteVault::open(&dir)?;
        let idle = run_sync_cycle(&tablet, &drive, &pinned)?;
        assert_eq!((idle.downloaded_bytes, idle.uploaded_bytes), (0, 0));
        std::fs::remove_file(tablet.blobs().pdf_path(&hash))?;
        let pull = run_sync_cycle(&tablet, &drive, &cfg)?;
        assert_eq!((pull.files_downloaded, pull.downloaded_bytes), (1, 4));
        let (new_hash, _) = tablet.blobs().put_pdf(b"another")?;
        let mut another = Item::new(new_id(), "New paper".into());
        another.pdf_sha256 = Some(new_hash);
        tablet.upsert_item(another)?;
        let push = run_sync_cycle(&tablet, &drive, &cfg)?;
        assert_eq!(push.blobs_uploaded, 1);
        assert!(push.uploaded_bytes >= 7);
        assert_eq!(drive.listings.load(Ordering::Relaxed), count);
        tablet.with_index(|idx| idx.reset_sync_state())?;
        assert!(
            tablet
                .with_index(|idx| idx.get_sync_kv(CACHE_KEY))?
                .is_none()
        );
        Ok(())
    }
}
