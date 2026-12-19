use anyhow::Result;
use paste_store::VaultDevice;
use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SyncMode {
    #[default]
    Disabled,
    LocalDir,
    GoogleDrive,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BlobCachePolicy {
    /// Desktop default: sync all PDFs and image blobs locally for full offline reading.
    #[default]
    Full,
    /// Tablet policy: proactively sync PDFs for Reading/Reproducing/Starred items + all canvas images.
    PinnedAndActive,
    /// Phone policy: keep catalog synced everywhere; fetch PDFs/canvases on demand when opened.
    OnDemand,
}

fn default_root_folder() -> String {
    "PasteLibrary".to_string()
}

fn default_true() -> bool {
    true
}

fn default_interval() -> u32 {
    60
}

fn default_compaction_threshold() -> usize {
    30
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncConfig {
    #[serde(default)]
    pub mode: SyncMode,
    #[serde(default)]
    pub local_dir_path: Option<String>,
    #[serde(default = "default_root_folder")]
    pub gdrive_root_folder: String,
    #[serde(default)]
    pub gdrive_client_id: Option<String>,
    #[serde(default)]
    pub gdrive_client_secret: Option<String>,
    #[serde(default = "default_true")]
    pub auto_sync: bool,
    #[serde(default = "default_interval")]
    pub auto_sync_interval_sec: u32,
    #[serde(default = "default_true")]
    pub export_open_mirror: bool,
    #[serde(default)]
    pub blob_cache_policy: BlobCachePolicy,
    /// Opt in per device. Never remove an attachment on first observation.
    #[serde(default)]
    pub auto_cleanup: bool,
    #[serde(default = "default_compaction_threshold")]
    pub compaction_threshold: usize,
}

impl Default for SyncConfig {
    fn default() -> Self {
        Self {
            mode: SyncMode::Disabled,
            local_dir_path: None,
            gdrive_root_folder: default_root_folder(),
            gdrive_client_id: None,
            gdrive_client_secret: None,
            auto_sync: true,
            auto_sync_interval_sec: default_interval(),
            export_open_mirror: true,
            blob_cache_policy: BlobCachePolicy::Full,
            auto_cleanup: false,
            compaction_threshold: default_compaction_threshold(),
        }
    }
}

impl SyncConfig {
    pub fn config_path(vault_root: &Path) -> PathBuf {
        vault_root.join("sync_config.json")
    }

    pub fn load(vault_root: &Path) -> Result<Self> {
        let p = Self::config_path(vault_root);
        if !p.exists() {
            return Ok(Self::default());
        }
        let raw = fs::read_to_string(&p)?;
        let mut cfg: SyncConfig = serde_json::from_str(&raw)?;
        if cfg.gdrive_root_folder.trim().is_empty() {
            cfg.gdrive_root_folder = default_root_folder();
        }
        if cfg.compaction_threshold == 0 {
            cfg.compaction_threshold = default_compaction_threshold();
        }
        if cfg.auto_sync_interval_sec < 10 {
            cfg.auto_sync_interval_sec = 10;
        }
        Ok(cfg)
    }

    pub fn save(&self, vault_root: &Path) -> Result<()> {
        let p = Self::config_path(vault_root);
        let bytes = serde_json::to_vec_pretty(self)?;
        write_private_atomic(&p, &bytes)
    }

    /// True if switching from `other` to `self` changes the remote storage destination,
    /// requiring a local sync watermark reset so the new remote receives full state.
    pub fn remote_target_changed(&self, other: &Self) -> bool {
        self.mode != other.mode
            || self.local_dir_path != other.local_dir_path
            || self.gdrive_root_folder != other.gdrive_root_folder
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GoogleAuthTokens {
    pub access_token: String,
    #[serde(default)]
    pub refresh_token: Option<String>,
    pub expires_at_ms: i64,
    #[serde(default)]
    pub account_email: Option<String>,
}

impl GoogleAuthTokens {
    pub fn auth_path(vault_root: &Path) -> PathBuf {
        vault_root.join("sync_auth.json")
    }

    pub fn load(vault_root: &Path) -> Result<Option<Self>> {
        let p = Self::auth_path(vault_root);
        if !p.exists() {
            return Ok(None);
        }
        let raw = fs::read_to_string(&p)?;
        Ok(Some(serde_json::from_str(&raw)?))
    }

    pub fn save(&self, vault_root: &Path) -> Result<()> {
        let p = Self::auth_path(vault_root);
        let bytes = serde_json::to_vec_pretty(self)?;
        write_private_atomic(&p, &bytes)
    }

    pub fn delete(vault_root: &Path) -> Result<()> {
        let p = Self::auth_path(vault_root);
        if p.exists() {
            fs::remove_file(p)?;
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", tag = "state")]
pub enum OAuthFlowState {
    #[default]
    Idle,
    WaitingBrowser {
        #[serde(rename = "authUrl")]
        auth_url: String,
        #[serde(rename = "redirectUri")]
        redirect_uri: String,
    },
    Succeeded {
        email: Option<String>,
    },
    Failed {
        error: String,
    },
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncReport {
    pub started_at_ms: i64,
    pub finished_at_ms: i64,
    pub catalog_ops_pushed: usize,
    pub catalog_ops_pulled: usize,
    pub canvas_ops_pushed: usize,
    pub canvas_ops_pulled: usize,
    pub snapshots_compacted: usize,
    pub blobs_uploaded: usize,
    pub blobs_downloaded: usize,
    /// Successfully transferred file payloads, excluding Drive listings and HTTP overhead.
    #[serde(default)]
    pub uploaded_bytes: u64,
    #[serde(default)]
    pub downloaded_bytes: u64,
    #[serde(default)]
    pub files_uploaded: usize,
    #[serde(default)]
    pub files_downloaded: usize,
    #[serde(default)]
    pub attachments_trashed: usize,
    #[serde(default)]
    pub cleanup_skipped: bool,
    pub exports_written: usize,
    pub pulled_any_changes: bool,
}

impl SyncReport {
    pub fn total_pushed(&self) -> usize {
        self.catalog_ops_pushed + self.canvas_ops_pushed + self.blobs_uploaded
    }

    pub fn total_pulled(&self) -> usize {
        self.catalog_ops_pulled + self.canvas_ops_pulled + self.blobs_downloaded
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncStatusSnapshot {
    pub config: SyncConfig,
    pub is_syncing: bool,
    pub gdrive_connected: bool,
    pub gdrive_email: Option<String>,
    pub oauth_status: OAuthFlowState,
    pub last_sync_at_ms: Option<i64>,
    pub last_report: Option<SyncReport>,
    pub last_error: Option<String>,
    pub device: VaultDevice,
}

fn write_private_atomic(dest: &Path, bytes: &[u8]) -> Result<()> {
    let parent = dest.parent().unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(parent)?;
    let tmp = parent.join(format!(".tmp_{}", uuid::Uuid::new_v4()));
    fs::write(&tmp, bytes)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(0o600));
    }
    fs::rename(&tmp, dest)?;
    Ok(())
}
