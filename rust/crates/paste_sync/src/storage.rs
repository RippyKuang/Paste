//! Cloud storage maintenance. Never use a device's offline cache as the inventory
//! of references: an on-demand device may not have opened any canvases yet.
use crate::attachments::{self, CACHE_KEY, Inventory, References};
use crate::{BlobCachePolicy, SyncTransport};
use anyhow::{Context, Result, ensure};
use paste_crdt::{CanvasCrdt, CatalogCrdt};
use paste_store::{BlobStore, PasteVault};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub(crate) const CLEANUP_KEY: &str = "attachment_cleanup";
const DAY: i64 = 86_400_000;
const GRACE: i64 = 30 * DAY;

#[derive(Default, Serialize, Deserialize)]
struct Watch {
    last_scan: i64,
    first_seen: BTreeMap<String, i64>,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StorageReport {
    pub total_files: usize,
    pub total_bytes: u64,
    pub unused_pdfs: usize,
    pub unused_images: usize,
    pub unused_bytes: u64,
    pub preview: String,
    pub trashed: usize,
}

struct Scan {
    report: StorageReport,
    unused: BTreeMap<String, u64>,
    cursor: Option<String>,
}

/// Replay the current remote document in memory, without fetching any PDF or
/// image or advancing the user's sync cursor. Missing updates abort cleanup.
fn read_updates(transport: &dyn SyncTransport, dir: &str) -> Result<Vec<Vec<u8>>> {
    let mut updates = Vec::new();
    for entry in transport.list_entries(dir)? {
        if entry.is_dir || !entry.name.ends_with(".loro") {
            continue;
        }
        ensure!(
            entry.name.starts_with("snap_") || entry.name.starts_with("ops_"),
            "发现未知的同步记录，已停止清理"
        );
        let bytes = transport
            .read_file(&entry.rel_path)?
            .context("云端文件已变动，请重新扫描")?;
        ensure!(!bytes.is_empty(), "云端同步记录为空，已停止清理");
        updates.push(bytes);
    }
    ensure!(!updates.is_empty(), "云端同步记录不完整，请先完成同步");
    Ok(updates)
}

fn scan(vault: &PasteVault, transport: &dyn SyncTransport) -> Result<Scan> {
    let (_, cursor) = transport.poll_changes_cursor(None)?;
    let inventory = Inventory::list(transport)?;
    let mut report = StorageReport {
        total_files: inventory.files.len(),
        total_bytes: inventory.files.values().sum(),
        ..Default::default()
    };
    let mut unused = inventory.files;
    if !unused.is_empty() {
        let catalog = CatalogCrdt::from_updates(&read_updates(transport, "sync/catalog")?)?;
        let mut refs = References::default();
        let policy = BlobCachePolicy::Full;
        let remote = catalog
            .list_items()?
            .into_iter()
            .map(|item| (item.id.clone(), item))
            .collect::<BTreeMap<_, _>>();
        for item in remote.values() {
            refs.include(item, Default::default(), policy);
        }
        for folder in transport.list_entries("sync/canvases")? {
            if !folder.is_dir {
                continue;
            }
            if let Some(item) = remote.get(&folder.name) {
                let updates = read_updates(transport, &folder.rel_path)?;
                let canvas = CanvasCrdt::from_updates(folder.name, &updates)?;
                refs.include(item, canvas.attachments(), policy);
            }
        }
        // A local, not-yet-pushed edit also protects its attachments.
        let local = References::local(vault, &attachments::items(vault)?, policy)?;
        unused.retain(|k, _| !refs.paths.contains_key(k) && !local.paths.contains_key(k));
    }
    report.unused_pdfs = unused
        .keys()
        .filter(|k| k.starts_with("blobs/pdf/"))
        .count();
    report.unused_images = unused.len() - report.unused_pdfs;
    report.unused_bytes = unused.values().sum();
    report.preview = BlobStore::sha256_hex(&serde_json::to_vec(&unused)?);
    Ok(Scan {
        report,
        unused,
        cursor,
    })
}

fn move_to_trash(vault: &PasteVault, transport: &dyn SyncTransport, scan: &mut Scan) -> Result<()> {
    if scan.unused.is_empty() {
        return Ok(());
    }
    if let Some(cursor) = scan.cursor.as_deref() {
        ensure!(
            !transport.poll_changes_cursor(Some(cursor))?.0,
            "扫描期间网盘有变动，请重新扫描"
        );
    }
    vault.with_index(|idx| idx.delete_sync_kv(CACHE_KEY))?;
    for path in scan.unused.keys() {
        if transport.trash_attachment(path)? {
            scan.report.trashed += 1;
        }
    }
    Ok(())
}

pub(crate) fn manage(
    vault: &PasteVault,
    transport: &dyn SyncTransport,
    preview: Option<&str>,
) -> Result<StorageReport> {
    let mut result = scan(vault, transport)?;
    if let Some(confirmed) = preview {
        ensure!(
            confirmed == result.report.preview,
            "待清理文件已变化，请重新扫描并确认"
        );
        move_to_trash(vault, transport, &mut result)?;
        vault.with_index(|idx| idx.delete_sync_kv(CLEANUP_KEY))?;
    }
    Ok(result.report)
}

/// First observation is always non-destructive. A file that becomes referenced
/// at a later scan must wait a fresh grace period.
pub(crate) fn auto_cleanup(
    vault: &PasteVault,
    transport: &dyn SyncTransport,
    now: i64,
) -> Result<usize> {
    let mut watch: Watch = vault
        .with_index(|idx| idx.get_sync_kv(CLEANUP_KEY))?
        .and_then(|raw| serde_json::from_str(&raw).ok())
        .unwrap_or_default();
    if now.saturating_sub(watch.last_scan) < DAY {
        return Ok(0);
    }
    // Do not repeat a failed scan on every automatic sync.
    watch.last_scan = now;
    vault.with_index(|idx| idx.set_sync_kv(CLEANUP_KEY, &serde_json::to_string(&watch)?))?;
    let mut result = scan(vault, transport)?;
    watch
        .first_seen
        .retain(|path, _| result.unused.contains_key(path));
    result.unused.retain(|path, _| {
        let first = watch.first_seen.entry(path.clone()).or_insert(now);
        now.saturating_sub(*first) >= GRACE
    });
    move_to_trash(vault, transport, &mut result)?;
    watch
        .first_seen
        .retain(|path, _| !result.unused.contains_key(path));
    vault.with_index(|idx| idx.set_sync_kv(CLEANUP_KEY, &serde_json::to_string(&watch)?))?;
    Ok(result.report.trashed)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{LocalDirTransport, SyncConfig, run_sync_cycle};
    use paste_model::{Item, new_id};
    use std::fs;

    fn add_pdf(vault: &PasteVault, data: &[u8]) -> Result<Item> {
        let mut item = Item::new(new_id(), "Paper".into());
        item.pdf_sha256 = Some(vault.blobs().put_pdf(data)?.0);
        item.page_count = 1;
        vault.upsert_item(item)
    }

    #[test]
    fn historical_files_are_not_synced_and_cleanup_is_reversible() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let a = PasteVault::open(tmp.path().join("a"))?;
        let b = PasteVault::open(tmp.path().join("b"))?;
        let root = tmp.path().join("remote");
        let remote = LocalDirTransport::new(&root)?;
        let cfg = SyncConfig::default();
        let paper = add_pdf(&a, b"primary")?;
        let other = add_pdf(&a, b"trash")?;
        let old = add_pdf(&a, b"removed")?;
        a.delete_item(&other.id)?;
        let supplement = tmp.path().join("extra.pdf");
        fs::write(&supplement, b"extra")?;
        let state = a.insert_pdfs(&paper.id, 1, "source:0", vec![(supplement, 2)])?;
        let extra_sha = &state.pdf_sources[0].sha256;
        let push = run_sync_cycle(&a, &remote, &cfg)?;
        assert_eq!(push.blobs_uploaded, 4);
        a.permanent_delete_item(&old.id)?;
        a.blobs().put_pdf(b"import cancelled")?;
        a.blobs().put_image(b"never inserted", "png")?;
        let removed = old.pdf_sha256.unwrap();
        let abandoned_image = format!("blobs/img/{}.png", BlobStore::sha256_hex(b"image"));
        remote.put_immutable_file(&abandoned_image, b"image", "image/png")?;
        fs::write(root.join("blobs/pdf/keep-me.pdf"), b"user file")?;
        assert_eq!(run_sync_cycle(&a, &remote, &cfg)?.blobs_uploaded, 0);

        // The phone has NO canvases and must still protect the extra PDF.
        let phone = SyncConfig {
            blob_cache_policy: BlobCachePolicy::OnDemand,
            ..cfg.clone()
        };
        assert_eq!(run_sync_cycle(&b, &remote, &phone)?.blobs_downloaded, 0);
        assert!(b.list_local_canvas_ids()?.is_empty());
        let info = manage(&b, &remote, None)?;
        assert_eq!(
            (
                info.total_files,
                info.unused_pdfs,
                info.unused_images,
                info.unused_bytes
            ),
            (5, 1, 1, 12)
        );
        assert!(manage(&b, &remote, Some("old preview")).is_err());
        assert_eq!(run_sync_cycle(&b, &remote, &cfg)?.blobs_downloaded, 3);
        assert!(b.blobs().has_pdf(extra_sha));
        assert!(b.blobs().has_pdf(&other.pdf_sha256.unwrap()));
        assert!(!b.blobs().has_pdf(&removed));
        let cleared = manage(&b, &remote, Some(&info.preview))?;
        assert_eq!(cleared.trashed, 2);
        assert_eq!(fs::read_dir(root.join(".paste-trash"))?.count(), 2);
        assert!(root.join("blobs/pdf/keep-me.pdf").exists());
        assert!(a.blobs().has_pdf(&removed));
        assert_eq!(run_sync_cycle(&a, &remote, &phone)?.blobs_uploaded, 0);
        assert!(!root.join(format!("blobs/pdf/{removed}.pdf")).exists());
        Ok(())
    }

    #[test]
    fn grace_period_resets_when_a_reference_returns_and_previews_expire() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let vault = PasteVault::open(tmp.path().join("a"))?;
        let peer = PasteVault::open(tmp.path().join("b"))?;
        let remote = LocalDirTransport::new(tmp.path().join("remote"))?;
        let cfg = SyncConfig::default();
        let paper = add_pdf(&vault, b"paper")?;
        run_sync_cycle(&vault, &remote, &cfg)?;
        vault.permanent_delete_item(&paper.id)?;
        run_sync_cycle(&vault, &remote, &cfg)?;
        let start = 50 * DAY;
        let before = manage(&vault, &remote, None)?;
        assert_eq!(before.unused_pdfs, 1);
        assert_eq!(auto_cleanup(&vault, &remote, start)?, 0);
        assert_eq!(auto_cleanup(&vault, &remote, start + 29 * DAY)?, 0);
        let same_pdf = add_pdf(&peer, b"paper")?;
        run_sync_cycle(&peer, &remote, &cfg)?;
        assert!(manage(&vault, &remote, Some(&before.preview)).is_err());
        assert_eq!(auto_cleanup(&vault, &remote, start + GRACE)?, 0);
        peer.permanent_delete_item(&same_pdf.id)?;
        run_sync_cycle(&peer, &remote, &cfg)?;
        assert_eq!(auto_cleanup(&vault, &remote, start + GRACE + DAY)?, 0);
        assert_eq!(auto_cleanup(&vault, &remote, start + 2 * GRACE)?, 0);
        assert_eq!(auto_cleanup(&vault, &remote, start + 2 * GRACE + DAY)?, 1);
        Ok(())
    }

    #[test]
    fn incomplete_catalog_never_authorizes_cleanup() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let vault = PasteVault::open(tmp.path().join("a"))?;
        let remote = LocalDirTransport::new(tmp.path().join("remote"))?;
        let name = format!("blobs/pdf/{}.pdf", BlobStore::sha256_hex(b"data"));
        remote.put_immutable_file(&name, b"data", "application/pdf")?;
        assert!(manage(&vault, &remote, None).is_err());
        remote.put_immutable_file(
            "sync/catalog/ops_1.loro",
            b"invalid",
            "application/octet-stream",
        )?;
        assert!(manage(&vault, &remote, None).is_err());
        assert_eq!(remote.read_file(&name)?.unwrap(), b"data");
        Ok(())
    }
}
