use crate::config::GoogleAuthTokens;
use crate::oauth::{percent_encode, refresh_access_token};
use crate::transport::{RemoteEntry, SyncTransport};
use anyhow::{Result, anyhow};
use parking_lot::Mutex;
use paste_model::now_ms;
use paste_store::PasteVault;
use serde::Deserialize;
use std::sync::Arc;
use std::time::Duration;

const DRIVE_API_BASE: &str = "https://www.googleapis.com/drive/v3";
const DRIVE_UPLOAD_BASE: &str = "https://www.googleapis.com/upload/drive/v3";
const FOLDER_MIME: &str = "application/vnd.google-apps.folder";

/// Google Drive REST API v3 backend scoped strictly to `drive.file`.
/// Creates and manages a visible user-owned folder (`My Drive/PasteLibrary/`)
/// with local SQLite folder-ID caching and `changes.list` incremental detection.
pub struct GoogleDriveTransport {
    vault: Arc<PasteVault>,
    root_folder_name: String,
    client_id: String,
    client_secret: Option<String>,
    tokens: Mutex<GoogleAuthTokens>,
    http: reqwest::blocking::Client,
}

#[derive(Debug, Deserialize)]
struct DriveFileObj {
    id: String,
    name: String,
    #[serde(default, rename = "mimeType")]
    mime_type: String,
    #[serde(default)]
    size: Option<String>,
}

#[derive(Debug, Deserialize)]
struct DriveListResp {
    #[serde(default)]
    files: Vec<DriveFileObj>,
    #[serde(default, rename = "nextPageToken")]
    next_page_token: Option<String>,
}

#[derive(Debug, Deserialize)]
struct StartPageTokenResp {
    #[serde(rename = "startPageToken")]
    start_page_token: String,
}

#[derive(Debug, Deserialize)]
struct ChangesListResp {
    #[serde(default)]
    changes: Vec<serde_json::Value>,
    #[serde(default, rename = "nextPageToken")]
    next_page_token: Option<String>,
    #[serde(default, rename = "newStartPageToken")]
    new_start_page_token: Option<String>,
}

impl GoogleDriveTransport {
    pub fn new(
        vault: Arc<PasteVault>,
        root_folder_name: String,
        client_id: String,
        client_secret: Option<String>,
        tokens: GoogleAuthTokens,
    ) -> Result<Self> {
        let http = reqwest::blocking::Client::builder()
            .timeout(Duration::from_secs(60))
            .user_agent("PasteAcademicReader/0.2")
            .build()?;
        Ok(Self {
            vault,
            root_folder_name: if root_folder_name.trim().is_empty() {
                "PasteLibrary".into()
            } else {
                root_folder_name.trim().to_string()
            },
            client_id,
            client_secret,
            tokens: Mutex::new(tokens),
            http,
        })
    }

    fn access_token(&self) -> Result<String> {
        let mut guard = self.tokens.lock();
        if now_ms() >= guard.expires_at_ms - 60_000 {
            let refreshed =
                refresh_access_token(&self.client_id, self.client_secret.as_deref(), &guard)?;
            refreshed.save(self.vault.root())?;
            *guard = refreshed;
        }
        Ok(guard.access_token.clone())
    }

    fn escape_q(s: &str) -> String {
        s.replace('\\', "\\\\").replace('\'', "\\'")
    }

    fn find_child_in_folder(
        &self,
        parent_id: &str,
        name: &str,
        only_folder: Option<bool>,
    ) -> Result<Option<DriveFileObj>> {
        let token = self.access_token()?;
        let mut q = format!(
            "'{}' in parents and name = '{}' and trashed = false",
            Self::escape_q(parent_id),
            Self::escape_q(name)
        );
        if let Some(is_folder) = only_folder {
            if is_folder {
                q.push_str(&format!(" and mimeType = '{FOLDER_MIME}'"));
            } else {
                q.push_str(&format!(" and mimeType != '{FOLDER_MIME}'"));
            }
        }
        let url = format!(
            "{DRIVE_API_BASE}/files?q={}&fields=files(id,name,mimeType,size)&pageSize=10&spaces=drive",
            percent_encode(&q)
        );
        let resp = self.http.get(&url).bearer_auth(&token).send()?;
        if !resp.status().is_success() {
            let status = resp.status();
            let body = resp.text().unwrap_or_default();
            return Err(anyhow!("Google Drive files.list failed ({status}): {body}"));
        }
        let parsed: DriveListResp = resp.json()?;
        Ok(parsed.files.into_iter().next())
    }

    fn create_folder(&self, parent_id: &str, name: &str) -> Result<String> {
        let token = self.access_token()?;
        let body = serde_json::json!({
            "name": name,
            "mimeType": FOLDER_MIME,
            "parents": [parent_id],
        });
        let resp = self
            .http
            .post(format!("{DRIVE_API_BASE}/files?fields=id,name"))
            .bearer_auth(&token)
            .json(&body)
            .send()?;
        if !resp.status().is_success() {
            let status = resp.status();
            let text = resp.text().unwrap_or_default();
            return Err(anyhow!(
                "Google Drive create folder '{name}' failed ({status}): {text}"
            ));
        }
        let created: DriveFileObj = resp.json()?;
        Ok(created.id)
    }

    /// Resolve a relative folder path (`""` -> `My Drive/<root_folder_name>`,
    /// `"sync/canvases/item1"` -> nested folders), creating missing folders when `create == true`.
    fn resolve_folder(&self, rel_dir: &str, create: bool) -> Result<Option<String>> {
        let norm = rel_dir.trim().trim_matches('/');
        if let Ok(Some(cached)) = self.vault.with_index(|idx| idx.get_drive_folder_id(norm)) {
            return Ok(Some(cached));
        }

        // First ensure/locate root folder in My Drive ("root")
        let root_id = match self.vault.with_index(|idx| idx.get_drive_folder_id(""))? {
            Some(id) => id,
            None => {
                let id = match self.find_child_in_folder("root", &self.root_folder_name, Some(true))?
                {
                    Some(f) => f.id,
                    None if create => self.create_folder("root", &self.root_folder_name)?,
                    None => return Ok(None),
                };
                self.vault.with_index(|idx| idx.set_drive_folder_id("", &id))?;
                id
            }
        };

        if norm.is_empty() {
            return Ok(Some(root_id));
        }

        let mut cur_id = root_id;
        let mut cur_path = String::new();
        for seg in norm.split('/').filter(|s| !s.is_empty()) {
            if !cur_path.is_empty() {
                cur_path.push('/');
            }
            cur_path.push_str(seg);
            if let Ok(Some(cached)) = self.vault.with_index(|idx| idx.get_drive_folder_id(&cur_path))
            {
                cur_id = cached;
                continue;
            }
            let next_id = match self.find_child_in_folder(&cur_id, seg, Some(true))? {
                Some(f) => f.id,
                None if create => self.create_folder(&cur_id, seg)?,
                None => return Ok(None),
            };
            self.vault
                .with_index(|idx| idx.set_drive_folder_id(&cur_path, &next_id))?;
            cur_id = next_id;
        }
        Ok(Some(cur_id))
    }

    fn split_parent_name(rel_path: &str) -> Result<(&str, &str)> {
        let norm = rel_path.trim().trim_matches('/');
        if norm.is_empty() {
            return Err(anyhow!("empty remote path"));
        }
        match norm.rsplit_once('/') {
            Some((dir, name)) => Ok((dir, name)),
            None => Ok(("", norm)),
        }
    }

    fn upload_multipart_new(
        &self,
        parent_id: &str,
        name: &str,
        bytes: &[u8],
        mime: &str,
    ) -> Result<()> {
        let token = self.access_token()?;
        let boundary = format!("paste_boundary_{}", uuid::Uuid::new_v4().simple());
        let meta = serde_json::json!({
            "name": name,
            "parents": [parent_id],
        })
        .to_string();

        let mut payload = Vec::with_capacity(meta.len() + bytes.len() + 256);
        payload.extend_from_slice(format!("--{boundary}\r\n").as_bytes());
        payload.extend_from_slice(b"Content-Type: application/json; charset=UTF-8\r\n\r\n");
        payload.extend_from_slice(meta.as_bytes());
        payload.extend_from_slice(format!("\r\n--{boundary}\r\n").as_bytes());
        payload.extend_from_slice(format!("Content-Type: {mime}\r\n\r\n").as_bytes());
        payload.extend_from_slice(bytes);
        payload.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());

        let resp = self
            .http
            .post(format!(
                "{DRIVE_UPLOAD_BASE}/files?uploadType=multipart&fields=id"
            ))
            .bearer_auth(&token)
            .header(
                "Content-Type",
                format!("multipart/related; boundary={boundary}"),
            )
            .body(payload)
            .send()?;
        if !resp.status().is_success() {
            let status = resp.status();
            let text = resp.text().unwrap_or_default();
            return Err(anyhow!(
                "Google Drive upload '{name}' failed ({status}): {text}"
            ));
        }
        Ok(())
    }

    fn patch_existing_media(&self, file_id: &str, bytes: &[u8], mime: &str) -> Result<()> {
        let token = self.access_token()?;
        let resp = self
            .http
            .patch(format!(
                "{DRIVE_UPLOAD_BASE}/files/{file_id}?uploadType=media&fields=id"
            ))
            .bearer_auth(&token)
            .header("Content-Type", mime)
            .body(bytes.to_vec())
            .send()?;
        if !resp.status().is_success() {
            let status = resp.status();
            let text = resp.text().unwrap_or_default();
            return Err(anyhow!(
                "Google Drive patch '{file_id}' failed ({status}): {text}"
            ));
        }
        Ok(())
    }
}

impl SyncTransport for GoogleDriveTransport {
    fn list_entries(&self, rel_dir: &str) -> Result<Vec<RemoteEntry>> {
        let norm = rel_dir.trim().trim_matches('/');
        let Some(folder_id) = self.resolve_folder(norm, false)? else {
            return Ok(Vec::new());
        };
        let token = self.access_token()?;
        let q = format!("'{}' in parents and trashed = false", Self::escape_q(&folder_id));

        let mut out = Vec::new();
        let mut page_token: Option<String> = None;
        loop {
            let mut url = format!(
                "{DRIVE_API_BASE}/files?q={}&fields=nextPageToken,files(id,name,mimeType,size)&pageSize=1000&spaces=drive",
                percent_encode(&q)
            );
            if let Some(ref pt) = page_token {
                url.push_str("&pageToken=");
                url.push_str(&percent_encode(pt));
            }
            let resp = self.http.get(&url).bearer_auth(&token).send()?;
            if resp.status().as_u16() == 404 {
                let _ = self.vault.with_index(|idx| idx.remove_drive_folder_id(norm));
                return Ok(Vec::new());
            }
            if !resp.status().is_success() {
                let status = resp.status();
                let body = resp.text().unwrap_or_default();
                return Err(anyhow!("Google Drive list '{norm}' failed ({status}): {body}"));
            }
            let parsed: DriveListResp = resp.json()?;
            for f in parsed.files {
                let rel_path = if norm.is_empty() {
                    f.name.clone()
                } else {
                    format!("{norm}/{}", f.name)
                };
                out.push(RemoteEntry {
                    name: f.name,
                    rel_path,
                    is_dir: f.mime_type == FOLDER_MIME,
                    size: f.size.and_then(|s| s.parse::<u64>().ok()).unwrap_or(0),
                });
            }
            match parsed.next_page_token {
                Some(pt) if !pt.is_empty() => page_token = Some(pt),
                _ => break,
            }
        }
        out.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(out)
    }

    fn read_file(&self, rel_path: &str) -> Result<Option<Vec<u8>>> {
        let (dir, name) = Self::split_parent_name(rel_path)?;
        let Some(folder_id) = self.resolve_folder(dir, false)? else {
            return Ok(None);
        };
        let Some(file) = self.find_child_in_folder(&folder_id, name, Some(false))? else {
            return Ok(None);
        };
        let token = self.access_token()?;
        let resp = self
            .http
            .get(format!("{DRIVE_API_BASE}/files/{}?alt=media", file.id))
            .bearer_auth(&token)
            .send()?;
        if resp.status().as_u16() == 404 {
            return Ok(None);
        }
        if !resp.status().is_success() {
            let status = resp.status();
            let text = resp.text().unwrap_or_default();
            return Err(anyhow!(
                "Google Drive download '{rel_path}' failed ({status}): {text}"
            ));
        }
        Ok(Some(resp.bytes()?.to_vec()))
    }

    fn put_immutable_file(&self, rel_path: &str, bytes: &[u8], mime: &str) -> Result<bool> {
        let (dir, name) = Self::split_parent_name(rel_path)?;
        let folder_id = self
            .resolve_folder(dir, true)?
            .ok_or_else(|| anyhow!("failed to resolve Drive folder: {dir}"))?;
        if self.find_child_in_folder(&folder_id, name, Some(false))?.is_some() {
            return Ok(false);
        }
        self.upload_multipart_new(&folder_id, name, bytes, mime)?;
        Ok(true)
    }

    fn upsert_mutable_file(&self, rel_path: &str, bytes: &[u8], mime: &str) -> Result<()> {
        let (dir, name) = Self::split_parent_name(rel_path)?;
        let folder_id = self
            .resolve_folder(dir, true)?
            .ok_or_else(|| anyhow!("failed to resolve Drive folder: {dir}"))?;
        if let Some(existing) = self.find_child_in_folder(&folder_id, name, Some(false))? {
            self.patch_existing_media(&existing.id, bytes, mime)
        } else {
            self.upload_multipart_new(&folder_id, name, bytes, mime)
        }
    }

    fn delete_file(&self, rel_path: &str) -> Result<()> {
        let (dir, name) = Self::split_parent_name(rel_path)?;
        let Some(folder_id) = self.resolve_folder(dir, false)? else {
            return Ok(());
        };
        let Some(file) = self.find_child_in_folder(&folder_id, name, Some(false))? else {
            return Ok(());
        };
        let token = self.access_token()?;
        let _ = self
            .http
            .delete(format!("{DRIVE_API_BASE}/files/{}", file.id))
            .bearer_auth(&token)
            .send()?;
        Ok(())
    }

    fn poll_changes_cursor(&self, prev_cursor: Option<&str>) -> Result<(bool, Option<String>)> {
        let token = self.access_token()?;
        let Some(cursor) = prev_cursor.filter(|s| !s.trim().is_empty()) else {
            let resp = self
                .http
                .get(format!("{DRIVE_API_BASE}/changes/startPageToken"))
                .bearer_auth(&token)
                .send()?;
            if !resp.status().is_success() {
                return Ok((true, None));
            }
            let parsed: StartPageTokenResp = resp.json()?;
            return Ok((true, Some(parsed.start_page_token)));
        };

        let mut page_token = cursor.to_string();
        let mut saw_changes = false;
        let mut latest_start_token = Some(cursor.to_string());
        loop {
            let url = format!(
                "{DRIVE_API_BASE}/changes?pageToken={}&restrictToMyDrive=true&fields=nextPageToken,newStartPageToken,changes(fileId,removed)",
                percent_encode(&page_token)
            );
            let resp = self.http.get(&url).bearer_auth(&token).send()?;
            if !resp.status().is_success() {
                return Ok((true, None));
            }
            let parsed: ChangesListResp = resp.json()?;
            if !parsed.changes.is_empty() {
                saw_changes = true;
            }
            if let Some(new_tok) = parsed.new_start_page_token {
                latest_start_token = Some(new_tok);
            }
            match parsed.next_page_token {
                Some(pt) if !pt.is_empty() => page_token = pt,
                _ => break,
            }
        }
        Ok((saw_changes, latest_start_token))
    }
}
