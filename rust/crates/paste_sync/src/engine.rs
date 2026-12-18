use crate::config::{
    BlobCachePolicy, GoogleAuthTokens, OAuthFlowState, SyncConfig, SyncMode, SyncReport,
    SyncStatusSnapshot,
};
use crate::gdrive::GoogleDriveTransport;
use crate::local_dir::LocalDirTransport;
use crate::oauth::{
    bind_loopback_listener, build_google_auth_url, exchange_code_for_tokens, generate_pkce_verifier,
    pkce_challenge_s256, wait_for_loopback_code,
};
use crate::transport::{RemoteEntry, SyncTransport};
use anyhow::{Result, anyhow};
use parking_lot::Mutex;
use paste_crdt::VersionVector;
use paste_model::{ReadingStatus, now_ms};
use paste_store::{BlobStore, PasteVault};
use std::collections::{BTreeSet, HashSet};
use std::fs;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

/// Execute one complete Local-First CRDT + Content-Addressed Blob sync cycle
/// against any `SyncTransport` (`GoogleDriveTransport` or `LocalDirTransport`).
///
/// Crucially, `PasteVault` locks are NEVER held across network/transport I/O.
pub fn run_sync_cycle(
    vault: &PasteVault,
    transport: &dyn SyncTransport,
    config: &SyncConfig,
) -> Result<SyncReport> {
    let mut report = SyncReport {
        started_at_ms: now_ms(),
        ..Default::default()
    };

    // 1. Ensure manifest.json exists remotely
    if transport.read_file("manifest.json")?.is_none() {
        if let Ok(manifest) = vault.manifest_bytes() {
            transport.upsert_mutable_file("manifest.json", &manifest, "application/json")?;
        }
    }

    // 2. Check remote changes cursor (O(1) on Google Drive)
    let prev_cursor = vault.with_index(|idx| idx.get_sync_kv("drive_start_page_token"))?;
    let (remote_may_have_changes, next_cursor) =
        transport.poll_changes_cursor(prev_cursor.as_deref())?;

    // 3. Sync Catalog CRDT (`sync/catalog/`)
    let cat_stats = sync_crdt_doc(
        vault,
        transport,
        "catalog",
        "sync/catalog",
        config.compaction_threshold,
        remote_may_have_changes || prev_cursor.is_none(),
        |vv| vault.export_catalog_delta_since(vv),
        || vault.export_catalog_snapshot(),
        || Ok(vault.catalog_vv_bytes()),
        |bytes| vault.import_catalog_bytes(bytes),
    )?;
    report.catalog_ops_pushed += cat_stats.ops_pushed;
    report.catalog_ops_pulled += cat_stats.ops_pulled;
    report.snapshots_compacted += cat_stats.compacted;
    if cat_stats.ops_pulled > 0 {
        report.pulled_any_changes = true;
    }

    // 4. Upload immutable files before publishing canvas references to them.
    let (up, remote_blobs) = upload_blobs(vault, transport)?;
    report.blobs_uploaded += up;

    // 5. Sync Per-Paper Spatial Canvases (`sync/canvases/<itemId>/`)
    let mut canvas_ids: BTreeSet<String> = vault.list_local_canvas_ids()?.into_iter().collect();
    if config.blob_cache_policy != BlobCachePolicy::OnDemand {
        for entry in transport.list_entries("sync/canvases")? {
            if entry.is_dir && !entry.name.starts_with('.') {
                canvas_ids.insert(entry.name);
            }
        }
    }

    for item_id in canvas_ids {
        let doc_key = format!("canvas:{item_id}");
        let rel_dir = format!("sync/canvases/{item_id}");
        let st = sync_crdt_doc(
            vault,
            transport,
            &doc_key,
            &rel_dir,
            config.compaction_threshold,
            remote_may_have_changes || prev_cursor.is_none(),
            |vv| vault.export_canvas_delta_since(&item_id, vv),
            || vault.export_canvas_snapshot(&item_id),
            || vault.canvas_vv_bytes(&item_id),
            |bytes| vault.import_canvas_bytes(&item_id, bytes),
        )?;
        report.canvas_ops_pushed += st.ops_pushed;
        report.canvas_ops_pulled += st.ops_pulled;
        report.snapshots_compacted += st.compacted;
        if st.ops_pulled > 0 {
            report.pulled_any_changes = true;
        }
    }

    // Resolve pinned PDFs after merging the canvases, so the first sync also
    // downloads files newly inserted on another device.
    let down = download_blobs(vault, transport, config.blob_cache_policy, remote_blobs)?;
    report.blobs_downloaded += down;
    report.pulled_any_changes |= down > 0;

    // 6. Optional Human-Readable Open Mirror (`exports/library.bib` & `exports/notes/...`)
    let should_write_exports = config.export_open_mirror
        && (report.total_pushed() > 0
            || report.total_pulled() > 0
            || prev_cursor.is_none());
    if should_write_exports {
        let bundle = vault.generate_open_exports_bundle()?;
        for (rel_path, bytes) in bundle {
            let mime = if rel_path.ends_with(".json") {
                "application/json"
            } else {
                "text/plain; charset=utf-8"
            };
            transport.upsert_mutable_file(&rel_path, &bytes, mime)?;
            report.exports_written += 1;
        }
    }

    // 7. Persist new changes cursor & timestamp
    report.finished_at_ms = now_ms();
    vault.with_index(|idx| {
        if let Some(ref cursor) = next_cursor {
            idx.set_sync_kv("drive_start_page_token", cursor)?;
        }
        idx.set_sync_kv("last_sync_at_ms", &report.finished_at_ms.to_string())?;
        idx.set_sync_kv("last_sync_report_json", &serde_json::to_string(&report)?)?;
        Ok(())
    })?;

    Ok(report)
}

/// On-demand pull for a single paper (used on mobile `OnDemand` cache policy when opening a paper):
/// downloads its PDF blob (if missing locally), its spatial canvas CRDT, and any referenced canvas images.
pub fn fetch_item_on_demand(
    vault: &PasteVault,
    transport: &dyn SyncTransport,
    item_id: &str,
    compaction_threshold: usize,
) -> Result<SyncReport> {
    let mut report = SyncReport {
        started_at_ms: now_ms(),
        ..Default::default()
    };

    if let Some(item) = vault.get_item(item_id)? {
        if let Some(ref sha) = item.pdf_sha256 {
            if !vault.blobs().has_pdf(sha) {
                let rel = format!("blobs/pdf/{sha}.pdf");
                if let Some(bytes) = transport.read_file(&rel)? {
                    vault.blobs().put_pdf(&bytes)?;
                    report.blobs_downloaded += 1;
                    report.pulled_any_changes = true;
                }
            }
        }
    }

    let doc_key = format!("canvas:{item_id}");
    let rel_dir = format!("sync/canvases/{item_id}");
    let st = sync_crdt_doc(
        vault,
        transport,
        &doc_key,
        &rel_dir,
        compaction_threshold,
        true,
        |vv| vault.export_canvas_delta_since(item_id, vv),
        || vault.export_canvas_snapshot(item_id),
        || vault.canvas_vv_bytes(item_id),
        |bytes| vault.import_canvas_bytes(item_id, bytes),
    )?;
    report.canvas_ops_pushed += st.ops_pushed;
    report.canvas_ops_pulled += st.ops_pulled;
    report.snapshots_compacted += st.compacted;
    if st.ops_pulled > 0 {
        report.pulled_any_changes = true;
    }

    // Download any spatial image blobs referenced inside this canvas
    if let Ok(canvas) = vault.get_canvas(item_id) {
        for source in &canvas.pdf_sources {
            let sha = &source.sha256;
            if !vault.blobs().has_pdf(sha) {
                if let Some(bytes) = transport.read_file(&format!("blobs/pdf/{sha}.pdf"))? {
                    vault.blobs().put_pdf(&bytes)?;
                    report.blobs_downloaded += 1;
                    report.pulled_any_changes = true;
                }
            }
        }
        for img in &canvas.images {
            if !vault.blobs().has_image(&img.img_sha256, &img.ext) {
                let rel = format!("blobs/img/{}.{}", img.img_sha256, img.ext);
                if let Some(bytes) = transport.read_file(&rel)? {
                    vault.blobs().put_image(&bytes, &img.ext)?;
                    report.blobs_downloaded += 1;
                    report.pulled_any_changes = true;
                }
            }
        }
    }

    report.finished_at_ms = now_ms();
    Ok(report)
}

struct DocSyncStats {
    ops_pushed: usize,
    ops_pulled: usize,
    compacted: usize,
}

#[allow(clippy::too_many_arguments)]
fn sync_crdt_doc<FDelta, FSnap, FVv, FImport>(
    vault: &PasteVault,
    transport: &dyn SyncTransport,
    doc_key: &str,
    rel_dir: &str,
    compaction_threshold: usize,
    scan_remote: bool,
    export_delta: FDelta,
    export_snapshot: FSnap,
    current_vv: FVv,
    import_bytes: FImport,
) -> Result<DocSyncStats>
where
    FDelta: Fn(&[u8]) -> Result<Option<Vec<u8>>>,
    FSnap: Fn() -> Result<Vec<u8>>,
    FVv: Fn() -> Result<Vec<u8>>,
    FImport: Fn(&[u8]) -> Result<()>,
{
    let mut stats = DocSyncStats {
        ops_pushed: 0,
        ops_pulled: 0,
        compacted: 0,
    };

    // Step 1: Read last pushed VersionVector & sequence number
    let (pushed_vv, mut next_seq) = vault.with_index(|idx| idx.get_sync_doc_state(doc_key))?;

    // Step 2: Capture the local upload boundary before exporting. An edit made
    // while the transport is busy must still be pending on the next cycle.
    let before_export = current_vv()?;
    let local_delta = export_delta(&pushed_vv)?;

    // Fast path: if remote reported zero changes and we have no local delta, skip listing
    if !scan_remote && local_delta.is_none() {
        return Ok(stats);
    }

    // Step 3: List remote snap_* and ops_* files, and import unseen remote state
    let entries = transport.list_entries(rel_dir)?;
    let mut snaps: Vec<(u64, RemoteEntry)> = Vec::new();
    let mut ops: Vec<RemoteEntry> = Vec::new();

    for e in entries {
        if e.is_dir || !e.name.ends_with(".loro") {
            continue;
        }
        if let Some(epoch) = parse_snap_epoch(&e.name) {
            snaps.push((epoch, e));
        } else if e.name.starts_with("ops_") {
            ops.push(e);
        }
    }
    snaps.sort_by_key(|(epoch, _)| *epoch);
    ops.sort_by(|a, b| a.name.cmp(&b.name));

    let remote_was_empty = snaps.is_empty() && ops.is_empty();
    let ts = now_ms();

    // Import highest-epoch snapshot if unseen
    if let Some((_, latest_snap)) = snaps.last() {
        let already_seen = vault.with_index(|idx| idx.has_seen_remote_file(&latest_snap.rel_path))?;
        if !already_seen {
            if let Some(bytes) = transport.read_file(&latest_snap.rel_path)? {
                import_bytes(&bytes)?;
                stats.ops_pulled += 1;
            }
            vault.with_index(|idx| {
                for (_, s) in &snaps {
                    idx.mark_seen_remote_file(&s.rel_path, ts)?;
                }
                Ok(())
            })?;
        }
    }

    // Import unseen ops_* from peer devices
    let own_prefix = format!("ops_{}_", vault.device().device_id);
    for op in &ops {
        let already_seen = vault.with_index(|idx| idx.has_seen_remote_file(&op.rel_path))?;
        if already_seen {
            continue;
        }
        if op.name.starts_with(&own_prefix) {
            vault.with_index(|idx| idx.mark_seen_remote_file(&op.rel_path, ts))?;
            continue;
        }
        if let Some(bytes) = transport.read_file(&op.rel_path)? {
            import_bytes(&bytes)?;
            stats.ops_pulled += 1;
        }
        vault.with_index(|idx| idx.mark_seen_remote_file(&op.rel_path, ts))?;
    }

    // Step 4: Upload local delta as an immutable append-only ops_<deviceId>_<seq>.loro file
    let bytes_to_push = match local_delta {
        Some(delta) => Some(delta),
        None if remote_was_empty && !pushed_vv.is_empty() => {
            // Remote directory was empty/recreated while local vault already has data
            Some(export_snapshot()?)
        }
        None => None,
    };

    let mut total_ops_on_remote = ops.len();
    let mut newly_pushed_rel: Option<String> = None;

    if let Some(payload) = bytes_to_push {
        if !payload.is_empty() {
            let file_name = format!("ops_{}_{:06}.loro", vault.device().device_id, next_seq);
            let rel_path = format!("{rel_dir}/{file_name}");
            transport.put_immutable_file(&rel_path, &payload, "application/octet-stream")?;
            vault.with_index(|idx| idx.mark_seen_remote_file(&rel_path, now_ms()))?;
            next_seq += 1;
            stats.ops_pushed += 1;
            total_ops_on_remote += 1;
            newly_pushed_rel = Some(rel_path);
        }
    }

    // Step 5: Acknowledge remote peers' updates, but never advance this
    // device's counter beyond the changes covered by this upload.
    if stats.ops_pushed > 0 || stats.ops_pulled > 0 || pushed_vv.is_empty() {
        let synced_vv = if stats.ops_pulled > 0 {
            let mut synced = VersionVector::decode(&before_export)?;
            for (&peer, &end) in VersionVector::decode(&current_vv()?)?.iter() {
                if peer != vault.device().peer_id {
                    synced.insert(peer, end);
                }
            }
            synced.encode()
        } else {
            before_export
        };
        if !synced_vv.is_empty() {
            vault.with_index(|idx| {
                idx.set_sync_doc_state(doc_key, &synced_vv, next_seq, now_ms())
            })?;
        }
    }

    // Step 6: Snapshot compaction when ops_* count exceeds threshold
    if compaction_threshold > 0 && total_ops_on_remote > compaction_threshold {
        let next_epoch = snaps.last().map(|(e, _)| *e).unwrap_or(0) + 1;
        let snap_bytes = export_snapshot()?;
        let hash8 = &BlobStore::sha256_hex(&snap_bytes)[..8];
        let snap_rel = format!("{rel_dir}/snap_{next_epoch:06}_{hash8}.loro");
        transport.put_immutable_file(&snap_rel, &snap_bytes, "application/octet-stream")?;
        vault.with_index(|idx| idx.mark_seen_remote_file(&snap_rel, now_ms()))?;
        stats.compacted += 1;

        // Clean up incorporated ops_* and superseded older snap_*
        for op in &ops {
            let _ = transport.delete_file(&op.rel_path);
            let _ = vault.with_index(|idx| idx.unmark_seen_remote_file(&op.rel_path));
        }
        if let Some(ref pushed_rel) = newly_pushed_rel {
            let _ = transport.delete_file(pushed_rel);
            let _ = vault.with_index(|idx| idx.unmark_seen_remote_file(pushed_rel));
        }
        for (_, old_snap) in &snaps {
            let _ = transport.delete_file(&old_snap.rel_path);
            let _ = vault.with_index(|idx| idx.unmark_seen_remote_file(&old_snap.rel_path));
        }
    }

    Ok(stats)
}

fn parse_snap_epoch(name: &str) -> Option<u64> {
    let rest = name.strip_prefix("snap_")?;
    let epoch_part = rest.split('_').next()?;
    epoch_part.parse::<u64>().ok()
}

struct RemoteBlobs {
    pdfs: HashSet<String>,
    images: HashSet<String>,
}

fn upload_blobs(
    vault: &PasteVault,
    transport: &dyn SyncTransport,
) -> Result<(usize, RemoteBlobs)> {
    let mut uploaded = 0usize;

    let remote_pdfs: HashSet<String> = transport
        .list_entries("blobs/pdf")?
        .into_iter()
        .filter(|e| !e.is_dir)
        .map(|e| e.name)
        .collect();
    let remote_imgs: HashSet<String> = transport
        .list_entries("blobs/img")?
        .into_iter()
        .filter(|e| !e.is_dir)
        .map(|e| e.name)
        .collect();

    // 1. Upload local blobs missing remotely
    for (kind, name, path) in vault.list_local_blobs()? {
        let already_remote = match kind.as_str() {
            "pdf" => remote_pdfs.contains(&name),
            "img" => remote_imgs.contains(&name),
            _ => true,
        };
        if already_remote {
            continue;
        }
        let bytes = fs::read(&path)?;
        let rel = format!("blobs/{kind}/{name}");
        let mime = guess_blob_mime(&kind, &name);
        if transport.put_immutable_file(&rel, &bytes, mime)? {
            uploaded += 1;
        }
    }

    Ok((uploaded, RemoteBlobs { pdfs: remote_pdfs, images: remote_imgs }))
}

fn download_blobs(
    vault: &PasteVault,
    transport: &dyn SyncTransport,
    policy: BlobCachePolicy,
    remote: RemoteBlobs,
) -> Result<usize> {
    let mut downloaded = 0usize;
    if policy == BlobCachePolicy::OnDemand {
        return Ok(0);
    }

    let pinned_pdf_shas: Option<HashSet<String>> = if policy == BlobCachePolicy::PinnedAndActive {
        let mut set = HashSet::new();
        for item in vault.list_all_items()? {
            if item.deleted {
                continue;
            }
            let active = item.starred
                || matches!(
                    item.reading_status,
                    ReadingStatus::Reading | ReadingStatus::Reproducing
                );
            if active {
                if let Ok(canvas) = vault.get_canvas(&item.id) {
                    set.extend(canvas.pdf_sources.into_iter().map(|src| src.sha256));
                }
                if let Some(sha) = item.pdf_sha256 {
                    set.insert(sha);
                }
            }
        }
        Some(set)
    } else {
        None
    };

    for pdf_name in &remote.pdfs {
        let Some(sha) = pdf_name.strip_suffix(".pdf") else {
            continue;
        };
        if vault.blobs().has_pdf(sha) {
            continue;
        }
        if let Some(ref allowed) = pinned_pdf_shas {
            if !allowed.contains(sha) {
                continue;
            }
        }
        let rel = format!("blobs/pdf/{pdf_name}");
        if let Some(bytes) = transport.read_file(&rel)? {
            vault.blobs().put_pdf(&bytes)?;
            downloaded += 1;
        }
    }

    for img_name in &remote.images {
        let Some((sha, ext)) = img_name.rsplit_once('.') else {
            continue;
        };
        if vault.blobs().has_image(sha, ext) {
            continue;
        }
        let rel = format!("blobs/img/{img_name}");
        if let Some(bytes) = transport.read_file(&rel)? {
            vault.blobs().put_image(&bytes, ext)?;
            downloaded += 1;
        }
    }

    Ok(downloaded)
}

fn guess_blob_mime(kind: &str, name: &str) -> &'static str {
    if kind == "pdf" {
        return "application/pdf";
    }
    let lower = name.to_ascii_lowercase();
    if lower.ends_with(".png") {
        "image/png"
    } else if lower.ends_with(".jpg") || lower.ends_with(".jpeg") {
        "image/jpeg"
    } else if lower.ends_with(".webp") {
        "image/webp"
    } else if lower.ends_with(".gif") {
        "image/gif"
    } else if lower.ends_with(".svg") {
        "image/svg+xml"
    } else {
        "application/octet-stream"
    }
}

// =============================================================================
// Thread-Safe Non-Blocking SyncCoordinator (owned by PasteEngine)
// =============================================================================

#[derive(Default)]
struct PendingManualOAuth {
    client_id: String,
    client_secret: Option<String>,
    redirect_uri: String,
    code_verifier: String,
}

#[derive(Default)]
struct SyncRuntimeState {
    oauth_state: OAuthFlowState,
    pending_oauth: Option<PendingManualOAuth>,
    last_report: Option<SyncReport>,
    last_error: Option<String>,
}

pub struct SyncCoordinator {
    vault: Arc<PasteVault>,
    is_syncing: Arc<AtomicBool>,
    oauth_gen: Arc<AtomicU64>,
    state: Arc<Mutex<SyncRuntimeState>>,
}

impl SyncCoordinator {
    pub fn new(vault: Arc<PasteVault>) -> Self {
        let last_report = vault
            .with_index(|idx| idx.get_sync_kv("last_sync_report_json"))
            .ok()
            .flatten()
            .and_then(|s| serde_json::from_str::<SyncReport>(&s).ok());
        Self {
            vault,
            is_syncing: Arc::new(AtomicBool::new(false)),
            oauth_gen: Arc::new(AtomicU64::new(0)),
            state: Arc::new(Mutex::new(SyncRuntimeState {
                last_report,
                ..Default::default()
            })),
        }
    }

    pub fn is_syncing(&self) -> bool {
        self.is_syncing.load(Ordering::SeqCst)
    }

    pub fn get_status(&self) -> Result<SyncStatusSnapshot> {
        let config = SyncConfig::load(self.vault.root())?;
        let auth = GoogleAuthTokens::load(self.vault.root()).ok().flatten();
        let last_sync_at_ms = self
            .vault
            .with_index(|idx| idx.get_sync_kv("last_sync_at_ms"))
            .ok()
            .flatten()
            .and_then(|s| s.parse::<i64>().ok());
        let rt = self.state.lock();
        Ok(SyncStatusSnapshot {
            config,
            is_syncing: self.is_syncing(),
            gdrive_connected: auth.is_some(),
            gdrive_email: auth.and_then(|a| a.account_email),
            oauth_status: rt.oauth_state.clone(),
            last_sync_at_ms,
            last_report: rt.last_report.clone(),
            last_error: rt.last_error.clone(),
            device: self.vault.device().clone(),
        })
    }

    pub fn save_config(&self, next: SyncConfig) -> Result<SyncStatusSnapshot> {
        let prev = SyncConfig::load(self.vault.root()).unwrap_or_default();
        if next.remote_target_changed(&prev) {
            self.vault.with_index(|idx| idx.reset_sync_state())?;
            let mut rt = self.state.lock();
            rt.last_error = None;
            rt.last_report = None;
        }
        next.save(self.vault.root())?;
        self.get_status()
    }

    /// Start desktop loopback OAuth 2.0 PKCE (`S256`) flow against Google Drive `drive.file`.
    /// Returns immediately with `{ authUrl, redirectUri }` while a background listener thread
    /// waits up to 180 seconds for the browser redirect.
    pub fn start_gdrive_oauth(
        &self,
        client_id: String,
        client_secret: Option<String>,
        root_folder: Option<String>,
    ) -> Result<(String, String)> {
        let cid = client_id.trim().to_string();
        if cid.is_empty() {
            return Err(anyhow!("请先填写 Google OAuth Client ID"));
        }

        // Persist OAuth client config (keeping current mode until authorized)
        let mut cfg = SyncConfig::load(self.vault.root()).unwrap_or_default();
        cfg.gdrive_client_id = Some(cid.clone());
        cfg.gdrive_client_secret = client_secret
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string);
        if let Some(rf) = root_folder.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            cfg.gdrive_root_folder = rf.to_string();
        }
        cfg.save(self.vault.root())?;

        let (listener, redirect_uri) = bind_loopback_listener()?;
        let verifier = generate_pkce_verifier();
        let challenge = pkce_challenge_s256(&verifier);
        let state_nonce = uuid::Uuid::new_v4().simple().to_string();
        let auth_url = build_google_auth_url(&cid, &redirect_uri, &state_nonce, &challenge);

        let my_gen = self.oauth_gen.fetch_add(1, Ordering::SeqCst) + 1;
        {
            let mut rt = self.state.lock();
            rt.oauth_state = OAuthFlowState::WaitingBrowser {
                auth_url: auth_url.clone(),
                redirect_uri: redirect_uri.clone(),
            };
            rt.pending_oauth = Some(PendingManualOAuth {
                client_id: cid.clone(),
                client_secret: cfg.gdrive_client_secret.clone(),
                redirect_uri: redirect_uri.clone(),
                code_verifier: verifier.clone(),
            });
            rt.last_error = None;
        }

        let vault = self.vault.clone();
        let state_arc = self.state.clone();
        let gen_arc = self.oauth_gen.clone();
        let redirect_clone = redirect_uri.clone();
        let secret_clone = cfg.gdrive_client_secret.clone();

        std::thread::spawn(move || {
            let outcome = wait_for_loopback_code(
                listener,
                &state_nonce,
                &gen_arc,
                my_gen,
                180,
            )
            .and_then(|code| {
                exchange_code_for_tokens(
                    &cid,
                    secret_clone.as_deref(),
                    &code,
                    &redirect_clone,
                    &verifier,
                )
            });

            if gen_arc.load(Ordering::SeqCst) != my_gen {
                return;
            }

            match outcome {
                Ok(tokens) => {
                    let email = tokens.account_email.clone();
                    if let Err(e) = finalize_gdrive_connection(&vault, &tokens) {
                        let mut rt = state_arc.lock();
                        rt.oauth_state = OAuthFlowState::Failed {
                            error: e.to_string(),
                        };
                        rt.last_error = Some(e.to_string());
                        return;
                    }
                    let mut rt = state_arc.lock();
                    rt.oauth_state = OAuthFlowState::Succeeded { email };
                    rt.pending_oauth = None;
                    rt.last_error = None;
                }
                Err(e) => {
                    let mut rt = state_arc.lock();
                    rt.oauth_state = OAuthFlowState::Failed {
                        error: e.to_string(),
                    };
                }
            }
        });

        Ok((auth_url, redirect_uri))
    }

    /// Manual OAuth code fallback (e.g. headless/remote environments).
    pub fn complete_gdrive_oauth_code(&self, code: &str) -> Result<SyncStatusSnapshot> {
        let pending = {
            let rt = self.state.lock();
            rt.pending_oauth
                .as_ref()
                .map(|p| {
                    (
                        p.client_id.clone(),
                        p.client_secret.clone(),
                        p.redirect_uri.clone(),
                        p.code_verifier.clone(),
                    )
                })
                .ok_or_else(|| anyhow!("请先点击「浏览器授权连接」生成授权链接"))?
        };

        // Cancel background loopback listener
        self.oauth_gen.fetch_add(1, Ordering::SeqCst);
        let tokens = exchange_code_for_tokens(
            &pending.0,
            pending.1.as_deref(),
            code.trim(),
            &pending.2,
            &pending.3,
        )?;
        let email = tokens.account_email.clone();
        finalize_gdrive_connection(&self.vault, &tokens)?;

        {
            let mut rt = self.state.lock();
            rt.oauth_state = OAuthFlowState::Succeeded { email };
            rt.pending_oauth = None;
            rt.last_error = None;
        }
        self.get_status()
    }

    pub fn disconnect_gdrive(&self) -> Result<SyncStatusSnapshot> {
        self.oauth_gen.fetch_add(1, Ordering::SeqCst);
        GoogleAuthTokens::delete(self.vault.root())?;
        let mut cfg = SyncConfig::load(self.vault.root()).unwrap_or_default();
        if cfg.mode == SyncMode::GoogleDrive {
            cfg.mode = SyncMode::Disabled;
            cfg.save(self.vault.root())?;
        }
        self.vault.with_index(|idx| idx.reset_sync_state())?;
        {
            let mut rt = self.state.lock();
            rt.oauth_state = OAuthFlowState::Idle;
            rt.pending_oauth = None;
            rt.last_error = None;
        }
        self.get_status()
    }

    fn build_transport(&self, config: &SyncConfig) -> Result<Box<dyn SyncTransport>> {
        match config.mode {
            SyncMode::Disabled => Err(anyhow!("云同步尚未启用")),
            SyncMode::LocalDir => {
                let path = config
                    .local_dir_path
                    .as_deref()
                    .filter(|s| !s.trim().is_empty())
                    .ok_or_else(|| anyhow!("请先选择本地云盘同步目录"))?;
                Ok(Box::new(LocalDirTransport::new(path)?))
            }
            SyncMode::GoogleDrive => {
                let cid = config
                    .gdrive_client_id
                    .as_deref()
                    .filter(|s| !s.trim().is_empty())
                    .ok_or_else(|| anyhow!("请先配置 Google OAuth Client ID"))?
                    .to_string();
                let tokens = GoogleAuthTokens::load(self.vault.root())?
                    .ok_or_else(|| anyhow!("尚未登录 Google Drive，请先完成授权"))?;
                Ok(Box::new(GoogleDriveTransport::new(
                    self.vault.clone(),
                    config.gdrive_root_folder.clone(),
                    cid,
                    config.gdrive_client_secret.clone(),
                    tokens,
                )?))
            }
        }
    }

    /// Spawn a non-blocking background sync thread (no-op if a sync is already running).
    pub fn trigger_sync_background(&self) -> bool {
        if self
            .is_syncing
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            return false;
        }
        let vault = self.vault.clone();
        let is_syncing = self.is_syncing.clone();
        let state = self.state.clone();
        std::thread::spawn(move || {
            let res = (|| -> Result<SyncReport> {
                let config = SyncConfig::load(vault.root())?;
                let transport = match config.mode {
                    SyncMode::Disabled => return Err(anyhow!("云同步尚未启用")),
                    SyncMode::LocalDir => {
                        let path = config
                            .local_dir_path
                            .as_deref()
                            .filter(|s| !s.trim().is_empty())
                            .ok_or_else(|| anyhow!("请先选择本地云盘同步目录"))?;
                        Box::new(LocalDirTransport::new(path)?) as Box<dyn SyncTransport>
                    }
                    SyncMode::GoogleDrive => {
                        let cid = config
                            .gdrive_client_id
                            .as_deref()
                            .filter(|s| !s.trim().is_empty())
                            .ok_or_else(|| anyhow!("请先配置 Google OAuth Client ID"))?
                            .to_string();
                        let tokens = GoogleAuthTokens::load(vault.root())?
                            .ok_or_else(|| anyhow!("尚未登录 Google Drive"))?;
                        Box::new(GoogleDriveTransport::new(
                            vault.clone(),
                            config.gdrive_root_folder.clone(),
                            cid,
                            config.gdrive_client_secret.clone(),
                            tokens,
                        )?) as Box<dyn SyncTransport>
                    }
                };
                run_sync_cycle(&vault, transport.as_ref(), &config)
            })();

            {
                let mut rt = state.lock();
                match res {
                    Ok(report) => {
                        rt.last_report = Some(report);
                        rt.last_error = None;
                    }
                    Err(e) => {
                        rt.last_error = Some(e.to_string());
                    }
                }
            }
            is_syncing.store(false, Ordering::SeqCst);
        });
        true
    }

    /// Execute a sync cycle synchronously (useful for tests & explicit foreground sync).
    pub fn run_sync_blocking(&self) -> Result<SyncReport> {
        if self
            .is_syncing
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            return Err(anyhow!("已有同步任务正在进行中"));
        }
        let res = (|| -> Result<SyncReport> {
            let config = SyncConfig::load(self.vault.root())?;
            let transport = self.build_transport(&config)?;
            run_sync_cycle(&self.vault, transport.as_ref(), &config)
        })();

        {
            let mut rt = self.state.lock();
            match &res {
                Ok(report) => {
                    rt.last_report = Some(report.clone());
                    rt.last_error = None;
                }
                Err(e) => {
                    rt.last_error = Some(e.to_string());
                }
            }
        }
        self.is_syncing.store(false, Ordering::SeqCst);
        res
    }

    pub fn fetch_item(&self, item_id: &str) -> Result<SyncReport> {
        let config = SyncConfig::load(self.vault.root())?;
        let transport = self.build_transport(&config)?;
        fetch_item_on_demand(
            &self.vault,
            transport.as_ref(),
            item_id,
            config.compaction_threshold,
        )
    }
}

fn finalize_gdrive_connection(vault: &PasteVault, tokens: &GoogleAuthTokens) -> Result<()> {
    tokens.save(vault.root())?;
    let mut cfg = SyncConfig::load(vault.root()).unwrap_or_default();
    let changed = cfg.mode != SyncMode::GoogleDrive;
    cfg.mode = SyncMode::GoogleDrive;
    cfg.save(vault.root())?;
    if changed {
        vault.with_index(|idx| idx.reset_sync_state())?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use paste_model::{Item, new_id};

    #[test]
    fn removal_during_sync_is_uploaded_on_the_next_cycle() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let remote = LocalDirTransport::new(dir.path().join("remote"))?;
        let desktop = PasteVault::open(dir.path().join("desktop"))?;
        let tablet = PasteVault::open(dir.path().join("tablet"))?;
        let cfg = SyncConfig::default();
        let folder = desktop.create_collection(None, "人形", "folder", "#64748B", 0)?;
        let mut paper = Item::new(new_id(), "An Introduction".into());
        paper.collection_ids.push(folder.id.clone());
        desktop.upsert_item(paper.clone())?;
        run_sync_cycle(&desktop, &remote, &cfg)?;
        run_sync_cycle(&tablet, &remote, &cfg)?;
        tablet.set_item_starred(&paper.id, true)?;
        run_sync_cycle(&tablet, &remote, &cfg)?;

        // A user edits the catalog while this device is fetching the star.
        sync_crdt_doc(
            &desktop,
            &remote,
            "catalog",
            "sync/catalog",
            30,
            true,
            |vv| {
                let delta = desktop.export_catalog_delta_since(vv)?;
                desktop.set_item_collection(&paper.id, &folder.id, false)?;
                Ok(delta)
            },
            || desktop.export_catalog_snapshot(),
            || Ok(desktop.catalog_vv_bytes()),
            |bytes| desktop.import_catalog_bytes(bytes),
        )?;
        assert!(desktop.get_item(&paper.id)?.unwrap().starred);
        drop(desktop);
        let desktop = PasteVault::open(dir.path().join("desktop"))?;
        assert_eq!(
            run_sync_cycle(&desktop, &remote, &cfg)?.catalog_ops_pushed,
            1
        );
        run_sync_cycle(&tablet, &remote, &cfg)?;
        assert!(
            tablet
                .get_item(&paper.id)?
                .unwrap()
                .collection_ids
                .is_empty()
        );
        assert_eq!(
            run_sync_cycle(&desktop, &remote, &cfg)?.catalog_ops_pushed,
            0
        );
        Ok(())
    }
}
