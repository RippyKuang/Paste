use anyhow::{Context, Result, anyhow};
use paste_model::{Author, Item, ItemType, Tag, new_id, zotero_keys};
use paste_store::PasteVault;
use rusqlite::{Connection, OpenFlags};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ZoteroDetectResult {
    pub found: bool,
    pub path: Option<String>,
    pub attachment_base_dir: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ZoteroImportSummary {
    #[serde(default)]
    pub zotero_dir: String,
    pub collections_imported: usize,
    pub items_imported: usize,
    #[serde(default)]
    pub items_updated: usize,
    pub tags_imported: usize,
    pub pdfs_attached: usize,
}

#[derive(Debug, Default)]
struct ParsedZoteroPrefs {
    data_dir: Option<String>,
    use_data_dir: Option<bool>,
    base_attachment_path: Option<String>,
}

/// Auto-detect the user's local Zotero data directory (`zotero.sqlite` + `storage/`)
/// across Linux, macOS, and Windows by checking:
/// 1. `PASTE_ZOTERO_DIR` environment variable override
/// 2. Zotero profile `prefs.js` (`extensions.zotero.dataDir` & `baseAttachmentPath`)
/// 3. Standard default data directories (`~/Zotero`, Snap, Flatpak)
pub fn detect_zotero_data_dir() -> ZoteroDetectResult {
    let mut detected_base_attachment: Option<String> = None;

    // 1. Explicit env override
    if let Ok(env_dir) = std::env::var("PASTE_ZOTERO_DIR") {
        let trimmed = env_dir.trim();
        if !trimmed.is_empty() {
            let p = PathBuf::from(trimmed);
            if p.join("zotero.sqlite").is_file() {
                return ZoteroDetectResult {
                    found: true,
                    path: Some(p.to_string_lossy().to_string()),
                    attachment_base_dir: None,
                };
            }
        }
    }

    let home = home_dir();

    // 2. Scan Zotero profile roots for prefs.js
    let mut profile_roots: Vec<PathBuf> = Vec::new();
    if let Some(ref h) = home {
        // Linux native, Snap, Flatpak
        profile_roots.push(h.join(".zotero").join("zotero"));
        profile_roots.push(
            h.join("snap")
                .join("zotero-snap")
                .join("common")
                .join(".zotero")
                .join("zotero"),
        );
        profile_roots.push(
            h.join(".var")
                .join("app")
                .join("org.zotero.Zotero")
                .join("data")
                .join("zotero"),
        );
        // macOS
        profile_roots.push(
            h.join("Library")
                .join("Application Support")
                .join("Zotero")
                .join("Profiles"),
        );
    }
    if let Ok(appdata) = std::env::var("APPDATA") {
        if !appdata.trim().is_empty() {
            profile_roots.push(
                PathBuf::from(appdata)
                    .join("Zotero")
                    .join("Zotero")
                    .join("Profiles"),
            );
        }
    }

    let mut profile_dirs: Vec<PathBuf> = Vec::new();
    for root in profile_roots {
        if !root.is_dir() {
            continue;
        }
        if root.join("prefs.js").is_file() {
            profile_dirs.push(root.clone());
        }
        if let Ok(entries) = fs::read_dir(&root) {
            for entry in entries.flatten() {
                let p = entry.path();
                if p.is_dir() && p.join("prefs.js").is_file() {
                    profile_dirs.push(p);
                }
            }
        }
    }

    for pdir in profile_dirs {
        let prefs_path = pdir.join("prefs.js");
        let Ok(content) = fs::read_to_string(&prefs_path) else {
            continue;
        };
        let prefs = parse_zotero_prefs_js(&content);
        if detected_base_attachment.is_none() {
            detected_base_attachment = prefs.base_attachment_path.clone();
        }
        if prefs.use_data_dir != Some(false) {
            if let Some(ref data_dir) = prefs.data_dir {
                let candidate = PathBuf::from(data_dir);
                if candidate.join("zotero.sqlite").is_file() {
                    return ZoteroDetectResult {
                        found: true,
                        path: Some(candidate.to_string_lossy().to_string()),
                        attachment_base_dir: detected_base_attachment,
                    };
                }
            }
        }
        let in_profile = pdir.join("zotero");
        if in_profile.join("zotero.sqlite").is_file() {
            return ZoteroDetectResult {
                found: true,
                path: Some(in_profile.to_string_lossy().to_string()),
                attachment_base_dir: detected_base_attachment,
            };
        }
    }

    // 3. Standard fallback directories
    if let Some(ref h) = home {
        let fallbacks = [
            h.join("Zotero"),
            h.join("snap").join("zotero-snap").join("common").join("Zotero"),
            h.join(".var")
                .join("app")
                .join("org.zotero.Zotero")
                .join("data")
                .join("Zotero"),
        ];
        for cand in fallbacks {
            if cand.join("zotero.sqlite").is_file() {
                return ZoteroDetectResult {
                    found: true,
                    path: Some(cand.to_string_lossy().to_string()),
                    attachment_base_dir: detected_base_attachment,
                };
            }
        }
    }

    ZoteroDetectResult {
        found: false,
        path: None,
        attachment_base_dir: detected_base_attachment,
    }
}

fn home_dir() -> Option<PathBuf> {
    std::env::var("HOME")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .or_else(|| {
            std::env::var("USERPROFILE")
                .ok()
                .filter(|s| !s.trim().is_empty())
        })
        .map(PathBuf::from)
}

fn parse_zotero_prefs_js(content: &str) -> ParsedZoteroPrefs {
    let mut out = ParsedZoteroPrefs::default();
    for line in content.lines() {
        let trimmed = line.trim();
        let Some(rest) = trimmed.strip_prefix("user_pref(") else {
            continue;
        };
        let Some(inner) = rest.strip_suffix(");") else {
            continue;
        };
        let Some((raw_key, raw_val)) = split_pref_args(inner) else {
            continue;
        };
        let key = unquote_js_string(raw_key.trim());
        let val = raw_val.trim();
        match key.as_deref() {
            Some("extensions.zotero.dataDir") => {
                if let Some(s) = unquote_js_string(val) {
                    if !s.trim().is_empty() {
                        out.data_dir = Some(s);
                    }
                }
            }
            Some("extensions.zotero.useDataDir") => {
                if val == "true" {
                    out.use_data_dir = Some(true);
                } else if val == "false" {
                    out.use_data_dir = Some(false);
                }
            }
            Some("extensions.zotero.baseAttachmentPath") => {
                if let Some(s) = unquote_js_string(val) {
                    if !s.trim().is_empty() {
                        out.base_attachment_path = Some(s);
                    }
                }
            }
            _ => {}
        }
    }
    out
}

fn split_pref_args(inner: &str) -> Option<(&str, &str)> {
    let mut in_quotes = false;
    let mut escaped = false;
    for (idx, ch) in inner.char_indices() {
        if escaped {
            escaped = false;
            continue;
        }
        if ch == '\\' && in_quotes {
            escaped = true;
            continue;
        }
        if ch == '"' {
            in_quotes = !in_quotes;
            continue;
        }
        if ch == ',' && !in_quotes {
            return Some((&inner[..idx], &inner[idx + 1..]));
        }
    }
    None
}

fn unquote_js_string(raw: &str) -> Option<String> {
    let inner = raw.strip_prefix('"')?.strip_suffix('"')?;
    let mut out = String::with_capacity(inner.len());
    let mut chars = inner.chars();
    while let Some(c) = chars.next() {
        if c == '\\' {
            match chars.next() {
                Some('n') => out.push('\n'),
                Some('r') => out.push('\r'),
                Some('t') => out.push('\t'),
                Some('\\') => out.push('\\'),
                Some('"') => out.push('"'),
                Some(other) => out.push(other),
                None => break,
            }
        } else {
            out.push(c);
        }
    }
    Some(out)
}

/// Non-destructively import or incrementally sync a local Zotero library
/// (`zotero.sqlite` + `storage/`) into Paste, preserving the hierarchical collection tree,
/// many-to-many memberships, tags, bibliographic metadata, standalone PDFs, and PDF attachments.
///
/// Safe to invoke repeatedly: matches existing items by `zotero_key`, DOI, or `(title, year)`,
/// preserves Paste removals, reading status, stars and ratings, skips re-hashing existing PDFs, and
/// executes under a single batched CRDT + SQLite index commit.
pub fn import_zotero_data_dir(
    vault: &PasteVault,
    zotero_dir: impl AsRef<Path>,
) -> Result<ZoteroImportSummary> {
    let detected = detect_zotero_data_dir();
    let attachment_base = detected.attachment_base_dir.map(PathBuf::from);
    import_zotero_data_dir_with_base(vault, zotero_dir, attachment_base.as_deref())
}

pub fn import_zotero_data_dir_with_base(
    vault: &PasteVault,
    zotero_dir: impl AsRef<Path>,
    attachment_base_dir: Option<&Path>,
) -> Result<ZoteroImportSummary> {
    let zdir = zotero_dir.as_ref();
    let sqlite_src = zdir.join("zotero.sqlite");
    if !sqlite_src.exists() {
        return Err(anyhow!("zotero.sqlite not found in {}", zdir.display()));
    }

    // Copy zotero.sqlite (+ WAL/SHM companions if present) into an isolated temp directory
    // so we never lock, modify, or conflict with a running Zotero instance!
    let tmp_dir = std::env::temp_dir().join(format!("paste_zotero_{}", uuid::Uuid::new_v4()));
    fs::create_dir_all(&tmp_dir)?;
    let tmp_db = tmp_dir.join("zotero_copy.sqlite");
    fs::copy(&sqlite_src, &tmp_db).with_context(|| "failed to copy zotero.sqlite")?;

    let wal_src = zdir.join("zotero.sqlite-wal");
    if wal_src.is_file() {
        let _ = fs::copy(&wal_src, tmp_dir.join("zotero_copy.sqlite-wal"));
    }
    let shm_src = zdir.join("zotero.sqlite-shm");
    if shm_src.is_file() {
        let _ = fs::copy(&shm_src, tmp_dir.join("zotero_copy.sqlite-shm"));
    }

    let result = run_zotero_migration(vault, zdir, &tmp_db, attachment_base_dir);
    let _ = fs::remove_dir_all(&tmp_dir);
    result
}

fn table_exists(conn: &Connection, table_name: &str) -> bool {
    conn.query_row(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1 LIMIT 1",
        [table_name],
        |_| Ok(()),
    )
    .is_ok()
}

fn column_exists(conn: &Connection, table_name: &str, column_name: &str) -> bool {
    let pragma = format!("PRAGMA table_info({table_name})");
    let Ok(mut stmt) = conn.prepare(&pragma) else {
        return false;
    };
    let Ok(rows) = stmt.query_map([], |r| r.get::<_, String>(1)) else {
        return false;
    };
    for name in rows.flatten() {
        if name.eq_ignore_ascii_case(column_name) {
            return true;
        }
    }
    false
}

fn resolve_attachment_pdf_path(
    zdir: &Path,
    attachment_base_dir: Option<&Path>,
    key: &str,
    raw_path: Option<&str>,
) -> Option<PathBuf> {
    if let Some(rp) = raw_path.map(str::trim).filter(|s| !s.is_empty()) {
        if let Some(rel) = rp.strip_prefix("storage:") {
            let direct = zdir.join("storage").join(key).join(rel);
            if direct.is_file() {
                return Some(direct);
            }
        } else if let Some(rel) = rp.strip_prefix("attachments:") {
            if let Some(base) = attachment_base_dir {
                let candidate = base.join(rel);
                if candidate.is_file() {
                    return Some(candidate);
                }
            }
        } else {
            let direct = PathBuf::from(rp);
            if direct.is_file() {
                return Some(direct);
            }
        }
    }

    // Fallback: scan zdir/storage/<key>/ for the first *.pdf file
    let storage_dir = zdir.join("storage").join(key);
    if let Ok(entries) = fs::read_dir(storage_dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            if p.is_file() {
                if let Some(ext) = p.extension().and_then(|e| e.to_str()) {
                    if ext.eq_ignore_ascii_case("pdf") {
                        return Some(p);
                    }
                }
            }
        }
    }
    None
}

fn ensure_zotero_key_in_extra(extra_bibtex: &str, key: &str) -> String {
    if key.trim().is_empty() || zotero_keys(extra_bibtex).any(|k| k == key) {
        return extra_bibtex.to_string();
    }
    if extra_bibtex.trim().is_empty() {
        format!("zotero_key:{key}")
    } else {
        format!("{}\nzotero_key:{key}", extra_bibtex.trim_end())
    }
}

fn merge_sorted_unique(existing: &[String], incoming: &[String]) -> Vec<String> {
    let mut set: HashSet<&str> = existing.iter().map(String::as_str).collect();
    for s in incoming {
        set.insert(s.as_str());
    }
    let mut out: Vec<String> = set.into_iter().map(str::to_string).collect();
    out.sort();
    out
}

fn run_zotero_migration(
    vault: &PasteVault,
    zdir: &Path,
    db_path: &Path,
    attachment_base_dir: Option<&Path>,
) -> Result<ZoteroImportSummary> {
    // Open the isolated temp copy READ_WRITE so SQLite cleanly replays WAL frames
    let conn = Connection::open_with_flags(db_path, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
    let has_libraries = table_exists(&conn, "libraries");
    let has_col_lib = has_libraries && column_exists(&conn, "collections", "libraryID");
    let has_item_lib = has_libraries && column_exists(&conn, "items", "libraryID");
    let has_deleted_cols = table_exists(&conn, "deletedCollections");
    let has_deleted_items = table_exists(&conn, "deletedItems");
    let has_feed_items = table_exists(&conn, "feedItems");

    let mut summary = ZoteroImportSummary {
        zotero_dir: zdir.to_string_lossy().to_string(),
        ..Default::default()
    };

    // 1. Read Zotero collections (excluding RSS feed libraries & deleted collections)
    struct ZCol {
        zid: i64,
        name: String,
        parent_zid: Option<i64>,
    }
    let mut zcols = Vec::new();
    {
        let mut col_where = vec!["1=1".to_string()];
        if has_col_lib {
            col_where.push(
                "libraryID NOT IN (SELECT libraryID FROM libraries WHERE type = 'feed')"
                    .to_string(),
            );
        }
        if has_deleted_cols {
            col_where.push(
                "collectionID NOT IN (SELECT collectionID FROM deletedCollections)".to_string(),
            );
        }
        let sql = format!(
            "SELECT collectionID, COALESCE(CAST(collectionName AS TEXT), ''), parentCollectionID FROM collections WHERE {} ORDER BY collectionID ASC",
            col_where.join(" AND ")
        );
        let mut stmt = conn.prepare(&sql)?;
        for row in stmt.query_map([], |r| {
            Ok(ZCol {
                zid: r.get(0)?,
                name: r.get(1)?,
                parent_zid: r.get(2)?,
            })
        })? {
            zcols.push(row?);
        }
    }

    // 2. Read Zotero regular bibliographic items + standalone PDF attachments
    struct ZItemRow {
        ziid: i64,
        key: String,
        type_name: String,
        standalone_pdf: Option<PathBuf>,
        standalone_raw_path: Option<String>,
    }

    let mut item_filters = Vec::new();
    if has_deleted_items {
        item_filters.push("i.itemID NOT IN (SELECT itemID FROM deletedItems)".to_string());
    }
    if has_item_lib {
        item_filters.push(
            "i.libraryID NOT IN (SELECT libraryID FROM libraries WHERE type = 'feed')".to_string(),
        );
    }
    if has_feed_items {
        item_filters.push("i.itemID NOT IN (SELECT itemID FROM feedItems)".to_string());
    }
    let extra_item_filter = if item_filters.is_empty() {
        String::new()
    } else {
        format!(" AND {}", item_filters.join(" AND "))
    };

    let mut zitems: Vec<ZItemRow> = Vec::new();
    {
        let sql = format!(
            "SELECT i.itemID, CAST(i.key AS TEXT), CAST(it.typeName AS TEXT)
             FROM items i
             JOIN itemTypes it ON it.itemTypeID = i.itemTypeID
             WHERE it.typeName NOT IN ('attachment', 'note', 'annotation')
             {extra_item_filter}
             ORDER BY i.itemID ASC"
        );
        let mut stmt = conn.prepare(&sql)?;
        for row in stmt.query_map([], |r| {
            Ok(ZItemRow {
                ziid: r.get(0)?,
                key: r.get(1)?,
                type_name: r.get(2)?,
                standalone_pdf: None,
                standalone_raw_path: None,
            })
        })? {
            zitems.push(row?);
        }
    }

    // Also include standalone PDF attachments (parentItemID IS NULL)
    if table_exists(&conn, "itemAttachments") {
        let sql = format!(
            "SELECT i.itemID, CAST(i.key AS TEXT), CAST(ia.path AS TEXT)
             FROM itemAttachments ia
             JOIN items i ON i.itemID = ia.itemID
             WHERE ia.parentItemID IS NULL
               AND (ia.contentType = 'application/pdf' OR LOWER(COALESCE(CAST(ia.path AS TEXT), '')) LIKE '%.pdf')
             {extra_item_filter}
             ORDER BY i.itemID ASC"
        );
        if let Ok(mut stmt) = conn.prepare(&sql) {
            if let Ok(rows) = stmt.query_map([], |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, Option<String>>(2)?,
                ))
            }) {
                for (ziid, key, raw_path) in rows.flatten() {
                    let resolved = resolve_attachment_pdf_path(
                        zdir,
                        attachment_base_dir,
                        &key,
                        raw_path.as_deref(),
                    );
                    zitems.push(ZItemRow {
                        ziid,
                        key,
                        type_name: "document".into(),
                        standalone_pdf: resolved,
                        standalone_raw_path: raw_path,
                    });
                }
            }
        }
    }

    let valid_item_ids: HashSet<i64> = zitems.iter().map(|it| it.ziid).collect();

    // 3. Read child PDF attachments for regular items
    let mut item_pdf_path: HashMap<i64, PathBuf> = HashMap::new();
    if table_exists(&conn, "itemAttachments") {
        let del_clause = if has_deleted_items {
            " AND i.itemID NOT IN (SELECT itemID FROM deletedItems)"
        } else {
            ""
        };
        let sql = format!(
            "SELECT ia.parentItemID, CAST(i.key AS TEXT), CAST(ia.path AS TEXT)
             FROM itemAttachments ia
             JOIN items i ON i.itemID = ia.itemID
             WHERE ia.parentItemID IS NOT NULL
               AND (ia.contentType = 'application/pdf' OR LOWER(COALESCE(CAST(ia.path AS TEXT), '')) LIKE '%.pdf')
             {del_clause}"
        );
        if let Ok(mut stmt) = conn.prepare(&sql) {
            if let Ok(rows) = stmt.query_map([], |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, Option<String>>(2)?,
                ))
            }) {
                for (parent_id, key, raw_path) in rows.flatten() {
                    if !valid_item_ids.contains(&parent_id) || item_pdf_path.contains_key(&parent_id)
                    {
                        continue;
                    }
                    if let Some(candidate) = resolve_attachment_pdf_path(
                        zdir,
                        attachment_base_dir,
                        &key,
                        raw_path.as_deref(),
                    ) {
                        item_pdf_path.insert(parent_id, candidate);
                    }
                }
            }
        }
    }

    // 4. Bulk-read collection memberships, itemTags, tags, itemData, and itemCreators
    let mut raw_item_cols: HashMap<i64, Vec<i64>> = HashMap::new();
    if table_exists(&conn, "collectionItems") {
        let mut stmt = conn.prepare("SELECT collectionID, itemID FROM collectionItems")?;
        for row in stmt.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?)))? {
            let (zcid, ziid) = row?;
            if valid_item_ids.contains(&ziid) {
                raw_item_cols.entry(ziid).or_default().push(zcid);
            }
        }
    }

    let mut raw_item_tags: HashMap<i64, Vec<i64>> = HashMap::new();
    let mut used_ztag_ids: HashSet<i64> = HashSet::new();
    if table_exists(&conn, "itemTags") {
        let mut stmt = conn.prepare("SELECT itemID, tagID FROM itemTags")?;
        for row in stmt.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?)))? {
            let (ziid, ztid) = row?;
            if valid_item_ids.contains(&ziid) {
                raw_item_tags.entry(ziid).or_default().push(ztid);
                used_ztag_ids.insert(ztid);
            }
        }
    }

    let mut ztags: HashMap<i64, String> = HashMap::new();
    if table_exists(&conn, "tags") {
        let mut stmt = conn.prepare("SELECT tagID, COALESCE(CAST(name AS TEXT), '') FROM tags")?;
        for row in stmt.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))? {
            let (ztid, name) = row?;
            let trimmed = name.trim().to_string();
            if !trimmed.is_empty() && used_ztag_ids.contains(&ztid) {
                ztags.insert(ztid, trimmed);
            }
        }
    }

    let mut all_fields: HashMap<i64, HashMap<String, String>> = HashMap::new();
    if table_exists(&conn, "itemData")
        && table_exists(&conn, "fields")
        && table_exists(&conn, "itemDataValues")
    {
        let mut stmt = conn.prepare(
            "SELECT id.itemID, CAST(f.fieldName AS TEXT), COALESCE(CAST(v.value AS TEXT), '')
             FROM itemData id
             JOIN fields f ON f.fieldID = id.fieldID
             JOIN itemDataValues v ON v.valueID = id.valueID",
        )?;
        for row in stmt.query_map([], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
            ))
        })? {
            let (ziid, field_name, val) = row?;
            if valid_item_ids.contains(&ziid) {
                all_fields.entry(ziid).or_default().insert(field_name, val);
            }
        }
    }

    let mut all_authors: HashMap<i64, Vec<Author>> = HashMap::new();
    if table_exists(&conn, "itemCreators") && table_exists(&conn, "creators") {
        let mut stmt = conn.prepare(
            "SELECT ic.itemID, CAST(c.firstName AS TEXT), CAST(c.lastName AS TEXT)
             FROM itemCreators ic
             JOIN creators c ON c.creatorID = ic.creatorID
             ORDER BY ic.itemID ASC, ic.orderIndex ASC",
        )?;
        for row in stmt.query_map([], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                Author {
                    given: r.get::<_, Option<String>>(1)?.unwrap_or_default(),
                    family: r.get::<_, Option<String>>(2)?.unwrap_or_default(),
                },
            ))
        })? {
            let (ziid, author) = row?;
            if valid_item_ids.contains(&ziid) {
                all_authors.entry(ziid).or_default().push(author);
            }
        }
    }

    // 5. Apply everything in ONE batched catalog lock + single CRDT/SQLite commit
    vault.with_catalog_batch(|catalog| {
        let mut mutated = false;

        // 5a. Deduplicate & insert collections topologically
        let existing_cols = catalog.list_collections();
        let mut col_by_parent_name: HashMap<(Option<String>, String), String> = HashMap::new();
        let mut next_col_order = existing_cols.len() as i32;
        for c in &existing_cols {
            col_by_parent_name.insert(
                (c.parent_id.clone(), c.name.trim().to_lowercase()),
                c.id.clone(),
            );
        }

        let mut col_id_map: HashMap<i64, String> = HashMap::new();
        let mut skipped_cols = HashSet::new();
        let mut pending = zcols;
        while !pending.is_empty() {
            let count = pending.len();
            let mut next_pending = Vec::new();
            for c in pending {
                // Children of a deleted folder must not reappear as root orphans.
                if c.parent_zid.is_some_and(|pid| skipped_cols.contains(&pid)) {
                    skipped_cols.insert(c.zid);
                    continue;
                }
                let parent = c.parent_zid.and_then(|pid| col_id_map.get(&pid).cloned());
                if c.parent_zid.is_some() && parent.is_none() {
                    next_pending.push(c);
                    continue;
                }
                if catalog.removed_zotero_collection(parent.as_deref(), &c.name) {
                    skipped_cols.insert(c.zid);
                    continue;
                }
                let key = (parent.clone(), c.name.trim().to_lowercase());
                let paste_id = if let Some(existing_id) = col_by_parent_name.get(&key) {
                    existing_id.clone()
                } else {
                    let created = catalog.create_collection(
                        &new_id(),
                        parent.as_deref(),
                        c.name.trim(),
                        "folder",
                        "#3B82F6",
                        next_col_order,
                    )?;
                    next_col_order += 1;
                    summary.collections_imported += 1;
                    mutated = true;
                    col_by_parent_name.insert(key, created.id.clone());
                    created.id
                };
                col_id_map.insert(c.zid, paste_id);
            }
            pending = next_pending;
            // Missing or cyclic parent references fall back to the same root rules.
            if pending.len() == count {
                for c in &mut pending {
                    c.parent_zid = None;
                }
            }
        }

        // 5b. Index existing tags. Only create a tag once a live paper needs it.
        let existing_tags = catalog.list_tags();
        let mut tag_by_name: HashMap<String, String> = HashMap::new();
        for t in &existing_tags {
            tag_by_name.insert(t.name.trim().to_lowercase(), t.id.clone());
        }
        ztags.retain(|_, name| !catalog.removed_zotero_tag(name));

        // 5c. Pre-index existing items for fast idempotent matching
        let mut existing_items = catalog.list_items()?;
        let mut deleted_zotero_keys = catalog.purged_zotero_keys();
        let mut by_zotero_key: HashMap<String, usize> = HashMap::new();
        let mut by_doi: HashMap<String, usize> = HashMap::new();
        let mut by_title_year: HashMap<(String, Option<i32>), usize> = HashMap::new();

        for (idx, it) in existing_items.iter().enumerate() {
            // A paper with the same title must not take over a standalone canvas.
            if it.item_type == ItemType::Note {
                continue;
            }
            let keys = zotero_keys(&it.extra_bibtex);
            if it.deleted {
                deleted_zotero_keys.extend(keys.map(str::to_owned));
                continue;
            }
            for key in keys {
                by_zotero_key.insert(key.to_owned(), idx);
            }
            if let Some(ref doi) = it.doi {
                let norm = doi.trim().to_lowercase();
                if !norm.is_empty() {
                    by_doi.entry(norm).or_insert(idx);
                }
            }
            let norm_title = it.title.trim().to_lowercase();
            if !norm_title.is_empty() {
                by_title_year.entry((norm_title, it.year)).or_insert(idx);
            }
        }

        // 5d. Upsert items (create new or incrementally update existing)
        for zitem in zitems {
            // Respect user's explicit deletion inside Paste
            if deleted_zotero_keys.contains(&zitem.key) {
                continue;
            }

            let fields = all_fields.remove(&zitem.ziid).unwrap_or_default();
            let authors = all_authors.remove(&zitem.ziid).unwrap_or_default();

            let title = fields
                .get("title")
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .or_else(|| {
                    zitem
                        .standalone_pdf
                        .as_deref()
                        .and_then(|p| p.file_name())
                        .and_then(|s| s.to_str())
                        .map(str::to_string)
                })
                .or_else(|| {
                    zitem
                        .standalone_raw_path
                        .as_deref()
                        .map(|rp| rp.strip_prefix("storage:").unwrap_or(rp))
                        .and_then(|p| Path::new(p).file_name())
                        .and_then(|s| s.to_str())
                        .map(str::to_string)
                })
                .unwrap_or_else(|| format!("Zotero Item #{}", zitem.ziid));

            let year = fields.get("date").and_then(|date_str| {
                date_str
                    .split(|c: char| !c.is_ascii_digit())
                    .find(|s| s.len() == 4)
                    .and_then(|y| y.parse::<i32>().ok())
            });
            let venue = fields
                .get("publicationTitle")
                .or_else(|| fields.get("proceedingsTitle"))
                .or_else(|| fields.get("conferenceName"))
                .cloned()
                .unwrap_or_default();
            let doi = fields
                .get("DOI")
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());
            let url = fields
                .get("url")
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());
            let abstract_text = fields.get("abstractNote").cloned().unwrap_or_default();

            let mut incoming_col_ids: Vec<String> = raw_item_cols
                .remove(&zitem.ziid)
                .unwrap_or_default()
                .into_iter()
                .filter_map(|zcid| col_id_map.get(&zcid).cloned())
                .collect();
            let mut incoming_tag_ids = Vec::new();
            for ztid in raw_item_tags.remove(&zitem.ziid).unwrap_or_default() {
                let Some(name) = ztags.get(&ztid) else { continue };
                let key = name.to_lowercase();
                if let Some(id) = tag_by_name.get(&key) {
                    incoming_tag_ids.push(id.clone());
                } else {
                    let tag = Tag {
                        id: new_id(),
                        name: name.clone(),
                        color: "#64748B".into(),
                    };
                    catalog.import_zotero_tag(&tag)?;
                    summary.tags_imported += 1;
                    mutated = true;
                    tag_by_name.insert(key, tag.id.clone());
                    incoming_tag_ids.push(tag.id);
                }
            }

            let pdf_candidate = zitem
                .standalone_pdf
                .as_ref()
                .or_else(|| item_pdf_path.get(&zitem.ziid));

            // Try matching an existing non-deleted Paste item
            let matched_idx = by_zotero_key
                .get(&zitem.key)
                .copied()
                .or_else(|| {
                    doi.as_ref()
                        .and_then(|d| by_doi.get(&d.to_lowercase()).copied())
                })
                .or_else(|| {
                    by_title_year
                        .get(&(title.trim().to_lowercase(), year))
                        .copied()
                });

            if let Some(idx) = matched_idx {
                let existing = &existing_items[idx];
                let mut updated = existing.clone();
                let mut changed = false;

                // Import new memberships without undoing explicit Paste edits.
                // Filter before comparing so an unchanged source produces no new ops.
                incoming_col_ids
                    .retain(|id| catalog.collection_membership(&existing.id, id) != Some(false));
                incoming_tag_ids
                    .retain(|id| catalog.tag_membership(&existing.id, id) != Some(false));
                let merged_cols = merge_sorted_unique(&existing.collection_ids, &incoming_col_ids);
                if merged_cols != existing.collection_ids {
                    updated.collection_ids = merged_cols;
                    changed = true;
                }
                let merged_tags = merge_sorted_unique(&existing.tag_ids, &incoming_tag_ids);
                if merged_tags != existing.tag_ids {
                    updated.tag_ids = merged_tags;
                    changed = true;
                }
                let new_extra = ensure_zotero_key_in_extra(&existing.extra_bibtex, &zitem.key);
                if new_extra != existing.extra_bibtex {
                    updated.extra_bibtex = new_extra;
                    changed = true;
                }
                if updated.authors.is_empty() && !authors.is_empty() {
                    updated.authors = authors;
                    changed = true;
                }
                if updated.year.is_none() && year.is_some() {
                    updated.year = year;
                    changed = true;
                }
                if updated.venue.is_empty() && !venue.is_empty() {
                    updated.venue = venue;
                    changed = true;
                }
                if updated.doi.is_none() && doi.is_some() {
                    updated.doi = doi;
                    changed = true;
                }
                if updated.url.is_none() && url.is_some() {
                    updated.url = url;
                    changed = true;
                }
                if updated.abstract_text.is_empty() && !abstract_text.is_empty() {
                    updated.abstract_text = abstract_text;
                    changed = true;
                }

                // Only copy & hash PDF if we don't already have its blob in the vault
                let has_existing_pdf = updated
                    .pdf_sha256
                    .as_deref()
                    .map(|sha| vault.blobs().has_pdf(sha))
                    .unwrap_or(false);
                if !has_existing_pdf {
                    if let Some(pdf_path) = pdf_candidate {
                        if let Ok((sha, _)) = vault.blobs().put_pdf_file(pdf_path) {
                            updated.pdf_sha256 = Some(sha);
                            summary.pdfs_attached += 1;
                            changed = true;
                        }
                    }
                }

                if changed {
                    catalog.upsert_item(&updated)?;
                    existing_items[idx] = updated;
                    by_zotero_key.insert(zitem.key, idx);
                    summary.items_updated += 1;
                    mutated = true;
                }
            } else {
                let mut item = Item::new(new_id(), title.clone());
                item.item_type = ItemType::from_str_lossy(&zitem.type_name);
                item.authors = authors;
                item.year = year;
                item.venue = venue;
                item.doi = doi.clone();
                item.url = url;
                item.abstract_text = abstract_text;
                item.extra_bibtex = format!("zotero_key:{}", zitem.key);
                item.collection_ids = merge_sorted_unique(&[], &incoming_col_ids);
                item.tag_ids = merge_sorted_unique(&[], &incoming_tag_ids);
                item.citekey = item.generate_citekey();

                if let Some(pdf_path) = pdf_candidate {
                    if let Ok((sha, _)) = vault.blobs().put_pdf_file(pdf_path) {
                        item.pdf_sha256 = Some(sha);
                        summary.pdfs_attached += 1;
                    }
                }

                catalog.upsert_item(&item)?;
                let new_idx = existing_items.len();
                by_zotero_key.insert(zitem.key, new_idx);
                if let Some(ref d) = doi {
                    by_doi.entry(d.to_lowercase()).or_insert(new_idx);
                }
                by_title_year
                    .entry((title.trim().to_lowercase(), year))
                    .or_insert(new_idx);
                existing_items.push(item);

                summary.items_imported += 1;
                mutated = true;
            }
        }

        Ok((summary, mutated))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use paste_model::ReadingStatus;
    use tempfile::tempdir;

    #[test]
    fn parses_zotero_prefs_js_cleanly() {
        let content = r#"
user_pref("extensions.zotero.dataDir", "/home/researcher/Zotero");
user_pref("extensions.zotero.useDataDir", true);
user_pref("extensions.zotero.baseAttachmentPath", "/home/researcher/Papers\\PDFs");
"#;
        let parsed = parse_zotero_prefs_js(content);
        assert_eq!(parsed.data_dir.as_deref(), Some("/home/researcher/Zotero"));
        assert_eq!(parsed.use_data_dir, Some(true));
        assert_eq!(
            parsed.base_attachment_path.as_deref(),
            Some("/home/researcher/Papers\\PDFs")
        );
    }

    fn zotero_tags_db(source: &Path) -> Result<Connection> {
        fs::create_dir(source)?;
        let db = Connection::open(source.join("zotero.sqlite"))?;
        db.execute_batch(
            "CREATE TABLE collections (collectionID INTEGER PRIMARY KEY, collectionName TEXT, parentCollectionID INTEGER);
             CREATE TABLE tags (tagID INTEGER PRIMARY KEY, name TEXT);
             CREATE TABLE itemTypes (itemTypeID INTEGER PRIMARY KEY, typeName TEXT);
             CREATE TABLE items (itemID INTEGER PRIMARY KEY, itemTypeID INTEGER, key TEXT);
             CREATE TABLE itemTags (itemID INTEGER, tagID INTEGER);
             INSERT INTO itemTypes VALUES (1, 'journalArticle');",
        )?;
        Ok(db)
    }

    #[test]
    fn missing_papers_do_not_recreate_tags_on_startup() -> Result<()> {
        let dir = tempdir()?;
        let source = dir.path().join("zotero");
        let db = zotero_tags_db(&source)?;
        db.execute_batch(
            "INSERT INTO tags VALUES (1, 'Only purged'), (2, 'Only trashed'), (3, 'Shared');
             INSERT INTO items VALUES (10, 1, 'PAPER010'), (20, 1, 'PAPER020'), (30, 1, 'PAPER030');",
        )?;
        let path = dir.path().join("desktop");
        let desktop = PasteVault::open(&path)?;
        let import = |v: &PasteVault| import_zotero_data_dir_with_base(v, &source, None);
        import(&desktop)?;
        let papers = desktop.list_all_items()?;
        let id = |key: &str| {
            &papers.iter().find(|p| p.extra_bibtex.contains(key)).unwrap().id
        };
        desktop.delete_item(id("PAPER010"))?;
        desktop.permanent_delete_item(id("PAPER010"))?;
        desktop.delete_item(id("PAPER020"))?;
        drop(desktop);
        db.execute_batch("INSERT INTO itemTags VALUES (10,1), (20,2), (10,3), (30,3);")?;
        let desktop = PasteVault::open(&path)?;
        assert_eq!(import(&desktop)?.tags_imported, 1);
        let tags = desktop.list_tags();
        assert_eq!(tags.len(), 1);
        assert_eq!(tags[0].name, "Shared");
        assert_eq!(
            desktop.get_item(id("PAPER030"))?.unwrap().tag_ids,
            [tags[0].id.clone()]
        );
        assert_eq!(import(&desktop)?.tags_imported, 0);
        desktop.restore_item(id("PAPER020"))?;
        assert_eq!(import(&desktop)?.tags_imported, 1);
        Ok(())
    }

    #[test]
    fn concurrent_zotero_import_cannot_restore_a_deleted_tag() -> Result<()> {
        let dir = tempdir()?;
        let source = dir.path().join("zotero");
        let db = zotero_tags_db(&source)?;
        db.execute_batch(
            "INSERT INTO tags VALUES (1, 'Robot');
             INSERT INTO items VALUES (10, 1, 'PAPER010');",
        )?;
        let path = dir.path().join("desktop");
        let desktop = PasteVault::open(&path)?;
        let peer = PasteVault::open(dir.path().join("peer"))?;
        let import = |v: &PasteVault| import_zotero_data_dir_with_base(v, &source, None);
        import(&desktop)?;
        peer.import_catalog_bytes(&desktop.export_catalog_snapshot()?)?;
        db.execute_batch("INSERT INTO itemTags VALUES (10,1);")?;
        // Two offline imports give the same Zotero tag different local IDs.
        import(&desktop)?;
        import(&peer)?;
        let old = peer.export_catalog_snapshot()?;
        let tag_id = desktop.list_tags()[0].id.clone();
        assert_ne!(tag_id, peer.list_tags()[0].id);
        desktop.delete_tag(&tag_id)?;
        desktop.import_catalog_bytes(&old)?;
        drop(desktop);

        let desktop = PasteVault::open(&path)?;
        assert_eq!(import(&desktop)?.tags_imported, 0);
        peer.import_catalog_bytes(&desktop.export_catalog_snapshot()?)?;
        for v in [&desktop, &peer] {
            assert!(v.list_tags().is_empty());
            assert!(v.list_all_items()?[0].tag_ids.is_empty());
        }
        // A user can still deliberately create a fresh tag of the same name.
        let new = desktop.upsert_tag(Tag {
            name: "robot".into(),
            id: String::new(),
            color: "#00AABB".into(),
        })?;
        peer.import_catalog_bytes(&desktop.export_catalog_snapshot()?)?;
        assert_eq!(peer.list_tags().len(), 1);
        assert_eq!(peer.list_tags()[0].id, new.id);
        peer.delete_tag(&new.id)?;
        desktop.import_catalog_bytes(&peer.export_catalog_snapshot()?)?;
        assert!(desktop.list_tags().is_empty());
        Ok(())
    }

    #[test]
    fn zotero_keeps_paste_removals_across_sync_restart_and_metadata_updates() {
        let dir = tempdir().unwrap();
        let zdir = dir.path().join("zotero");
        fs::create_dir_all(&zdir).unwrap();
        let db = Connection::open(zdir.join("zotero.sqlite")).unwrap();
        db.execute_batch(
            r#"
            CREATE TABLE collections (collectionID INTEGER PRIMARY KEY, collectionName TEXT, parentCollectionID INTEGER);
            CREATE TABLE tags (tagID INTEGER PRIMARY KEY, name TEXT);
            CREATE TABLE itemTypes (itemTypeID INTEGER PRIMARY KEY, typeName TEXT);
            CREATE TABLE items (itemID INTEGER PRIMARY KEY, itemTypeID INTEGER, key TEXT);
            CREATE TABLE collectionItems (collectionID INTEGER, itemID INTEGER);
            CREATE TABLE itemTags (itemID INTEGER, tagID INTEGER);
            INSERT INTO collections VALUES (1, '人形', NULL), (2, 'VLM', NULL),
                (3, 'Empty', NULL), (4, 'Child', 3), (5, 'Empty', 2);
            INSERT INTO tags VALUES (10, 'Detach'), (11, 'Remove');
            INSERT INTO itemTypes VALUES (1, 'journalArticle');
            INSERT INTO items VALUES (100, 1, 'PAPER001'), (101, 1, 'PAPER002');
            INSERT INTO collectionItems VALUES (1, 100), (1, 101);
            INSERT INTO itemTags VALUES (100, 10), (101, 10), (100, 11);
            "#,
        )
        .unwrap();
        let desktop_path = dir.path().join("desktop");
        let desktop = PasteVault::open(&desktop_path).unwrap();
        let import =
            |vault: &PasteVault| import_zotero_data_dir_with_base(vault, &zdir, None).unwrap();
        import(&desktop);
        let mut items = desktop.list_all_items().unwrap();
        items.sort_by_key(|i| i.title.clone());
        let original = &items[0];
        let id = &original.id;
        let humanoid = &original.collection_ids[0];
        let tree = desktop.get_collection_tree().unwrap();
        let root_id = |name| {
            tree.iter()
                .find(|c| c.collection.name == name)
                .unwrap()
                .collection
                .id
                .clone()
        };
        let vlm = root_id("VLM");
        let tags = desktop.list_tags();
        let detach = &tags[0].id;
        let remove = &tags[1].id;

        // Send the desktop snapshot to another device, then merge only its edits.
        let tablet = PasteVault::open(dir.path().join("tablet")).unwrap();
        tablet
            .import_catalog_bytes(&desktop.export_catalog_snapshot().unwrap())
            .unwrap();
        let before = tablet.catalog_vv_bytes();
        tablet.set_item_collection(id, &vlm, true).unwrap();
        tablet.set_item_collection(id, humanoid, false).unwrap();
        tablet.set_item_tag(id, detach, false).unwrap();
        tablet.set_item_tag(id, remove, false).unwrap();
        tablet.delete_tag(remove).unwrap();
        tablet.delete_collection(&root_id("Empty")).unwrap();
        let delta = tablet.export_catalog_delta_since(&before).unwrap().unwrap();
        desktop.import_catalog_bytes(&delta).unwrap();
        drop(desktop);

        let desktop = PasteVault::open(&desktop_path).unwrap();
        let unchanged = desktop.catalog_vv_bytes();
        let summary = import(&desktop);
        assert_eq!(summary.items_updated, 0);
        assert_eq!(summary.tags_imported, 0);
        assert_eq!(summary.collections_imported, 0);
        assert_eq!(desktop.catalog_vv_bytes(), unchanged);
        let remaining = desktop.get_collection_tree().unwrap();
        assert_eq!(remaining.len(), 2);
        assert_eq!(
            remaining
                .iter()
                .find(|c| c.collection.id == vlm)
                .unwrap()
                .children
                .len(),
            1
        );
        assert_eq!(desktop.list_tags().len(), 1);
        let paper = desktop.get_item(id).unwrap().unwrap();
        assert_eq!(paper.collection_ids, [vlm.clone()]);
        assert!(paper.tag_ids.is_empty());
        let other = desktop.get_item(&items[1].id).unwrap().unwrap();
        assert_eq!(&other.collection_ids, &items[1].collection_ids);
        assert_eq!(&other.tag_ids, &items[1].tag_ids);

        // A stale metadata form must not silently undo an explicit removal.
        desktop.upsert_item(original.clone()).unwrap();
        let paper = desktop.get_item(id).unwrap().unwrap();
        assert_eq!(paper.collection_ids, [vlm]);
        assert!(paper.tag_ids.is_empty());
        // New source relationships and deliberate re-attachment still work.
        db.execute_batch(
            "INSERT INTO tags VALUES (12, 'New'); INSERT INTO itemTags VALUES (100, 12);
                          INSERT INTO collectionItems VALUES (5, 100);",
        )
        .unwrap();
        assert_eq!(import(&desktop).items_updated, 1);
        let paper = desktop.get_item(id).unwrap().unwrap();
        assert_eq!(paper.collection_ids.len(), 2);
        assert!(!paper.collection_ids.contains(humanoid));
        assert_eq!(paper.tag_ids.len(), 1);
        desktop.set_item_collection(id, humanoid, true).unwrap();
        desktop.set_item_tag(id, detach, true).unwrap();
        assert_eq!(import(&desktop).items_updated, 0);
        let paper = desktop.get_item(id).unwrap().unwrap();
        assert!(paper.collection_ids.contains(humanoid));
        assert!(paper.tag_ids.contains(detach));
    }

    #[test]
    fn imports_synthetic_zotero_sqlite_preserving_tree_and_many_to_many() {
        let dir = tempdir().unwrap();
        let zdir = dir.path().join("zotero");
        fs::create_dir_all(zdir.join("storage").join("ABCD1234")).unwrap();
        fs::write(
            zdir.join("storage").join("ABCD1234").join("paper.pdf"),
            b"%PDF-1.4 dummy",
        )
        .unwrap();

        let zdb = Connection::open(zdir.join("zotero.sqlite")).unwrap();
        zdb.execute_batch(
            r#"
            CREATE TABLE collections (collectionID INTEGER PRIMARY KEY, collectionName TEXT, parentCollectionID INTEGER);
            CREATE TABLE tags (tagID INTEGER PRIMARY KEY, name TEXT);
            CREATE TABLE itemTypes (itemTypeID INTEGER PRIMARY KEY, typeName TEXT);
            CREATE TABLE items (itemID INTEGER PRIMARY KEY, itemTypeID INTEGER, key TEXT);
            CREATE TABLE deletedItems (itemID INTEGER PRIMARY KEY);
            CREATE TABLE fields (fieldID INTEGER PRIMARY KEY, fieldName TEXT);
            CREATE TABLE itemDataValues (valueID INTEGER PRIMARY KEY, value TEXT);
            CREATE TABLE itemData (itemID INTEGER, fieldID INTEGER, valueID INTEGER);
            CREATE TABLE creators (creatorID INTEGER PRIMARY KEY, firstName TEXT, lastName TEXT);
            CREATE TABLE itemCreators (itemID INTEGER, creatorID INTEGER, orderIndex INTEGER);
            CREATE TABLE collectionItems (collectionID INTEGER, itemID INTEGER);
            CREATE TABLE itemTags (itemID INTEGER, tagID INTEGER);
            CREATE TABLE itemAttachments (itemID INTEGER, parentItemID INTEGER, contentType TEXT, path TEXT);

            INSERT INTO collections VALUES (1, 'Deep Learning', NULL);
            INSERT INTO collections VALUES (2, 'Transformers', 1);
            INSERT INTO collections VALUES (3, 'Favorites', NULL);
            INSERT INTO tags VALUES (10, 'seminal');
            INSERT INTO itemTypes VALUES (1, 'conferencePaper'), (2, 'attachment');
            INSERT INTO items VALUES (100, 1, 'PAPER001'), (101, 2, 'ABCD1234');
            INSERT INTO fields VALUES (1, 'title'), (2, 'date'), (3, 'DOI');
            INSERT INTO itemDataValues VALUES (1, 'Attention Is All You Need'), (2, '2017-06-12'), (3, '10.48550/arXiv.1706.03762');
            INSERT INTO itemData VALUES (100, 1, 1), (100, 2, 2), (100, 3, 3);
            INSERT INTO creators VALUES (1, 'Ashish', 'Vaswani');
            INSERT INTO itemCreators VALUES (100, 1, 0);
            INSERT INTO collectionItems VALUES (2, 100), (3, 100);
            INSERT INTO itemTags VALUES (100, 10);
            INSERT INTO itemAttachments VALUES (101, 100, 'application/pdf', 'storage:paper.pdf');
            "#,
        )
        .unwrap();
        drop(zdb);

        let vault = PasteVault::open(dir.path().join("paste_vault")).unwrap();
        let mut note = Item::new(new_id(), "Attention Is All You Need".into());
        note.item_type = ItemType::Note;
        note.year = Some(2017);
        let note = vault.upsert_item(note).unwrap();
        let summary = import_zotero_data_dir_with_base(&vault, &zdir, None).unwrap();
        assert_eq!(summary.collections_imported, 3);
        assert_eq!(summary.items_imported, 1);
        assert_eq!(summary.tags_imported, 1);
        assert_eq!(summary.pdfs_attached, 1);

        let tree = vault.get_collection_tree().unwrap();
        assert_eq!(tree.len(), 2);
        let items = vault.list_all_items().unwrap();
        assert_eq!(items.len(), 2);
        let paper = items.iter().find(|it| it.id != note.id).unwrap();
        assert_eq!(paper.title, note.title);
        assert_eq!(paper.collection_ids.len(), 2);
        assert_eq!(paper.tag_ids.len(), 1);
        assert!(paper.pdf_sha256.is_some());

        // Deletion in Paste must survive the next automatic Zotero import.
        let id = &paper.id;
        vault.delete_item(id).unwrap();
        let sync = import_zotero_data_dir_with_base(&vault, &zdir, None).unwrap();
        assert_eq!(sync.items_imported, 0);
        vault.restore_item(id).unwrap();
        assert_eq!(vault.get_item(id).unwrap().unwrap().collection_ids.len(), 2);
        vault.delete_item(id).unwrap();
        vault.permanent_delete_item(id).unwrap();
        drop(vault);

        let vault = PasteVault::open(dir.path().join("paste_vault")).unwrap();
        let sync = import_zotero_data_dir_with_base(&vault, &zdir, None).unwrap();
        assert_eq!(sync.items_imported, 0);
        let remaining = vault.list_all_items().unwrap();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].id, note.id);
        assert!(remaining[0].pdf_sha256.is_none());
        assert!(vault.list_trashed_items().unwrap().is_empty());
        assert!(zdir.join("storage/ABCD1234/paper.pdf").is_file());
    }

    #[test]
    fn excludes_rss_feeds_imports_standalone_pdfs_and_is_idempotent() {
        let dir = tempdir().unwrap();
        let zdir = dir.path().join("zotero_wal");
        fs::create_dir_all(zdir.join("storage").join("PAPERKEY")).unwrap();
        fs::write(
            zdir.join("storage").join("PAPERKEY").join("paper.pdf"),
            b"%PDF-1.4 main paper",
        )
        .unwrap();
        fs::create_dir_all(zdir.join("storage").join("STND0001")).unwrap();
        fs::write(
            zdir.join("storage")
                .join("STND0001")
                .join("AL_iLQR_Tutorial.pdf"),
            b"%PDF-1.4 standalone tutorial",
        )
        .unwrap();

        let zdb = Connection::open(zdir.join("zotero.sqlite")).unwrap();
        zdb.execute_batch(
            r#"
            PRAGMA journal_mode=WAL;
            CREATE TABLE libraries (libraryID INTEGER PRIMARY KEY, type TEXT);
            CREATE TABLE collections (collectionID INTEGER PRIMARY KEY, collectionName TEXT, parentCollectionID INTEGER, libraryID INTEGER);
            CREATE TABLE deletedCollections (collectionID INTEGER PRIMARY KEY);
            CREATE TABLE tags (tagID INTEGER PRIMARY KEY, name TEXT);
            CREATE TABLE itemTypes (itemTypeID INTEGER PRIMARY KEY, typeName TEXT);
            CREATE TABLE items (itemID INTEGER PRIMARY KEY, itemTypeID INTEGER, key TEXT, libraryID INTEGER);
            CREATE TABLE deletedItems (itemID INTEGER PRIMARY KEY);
            CREATE TABLE feedItems (itemID INTEGER PRIMARY KEY);
            CREATE TABLE fields (fieldID INTEGER PRIMARY KEY, fieldName TEXT);
            CREATE TABLE itemDataValues (valueID INTEGER PRIMARY KEY, value TEXT);
            CREATE TABLE itemData (itemID INTEGER, fieldID INTEGER, valueID INTEGER);
            CREATE TABLE creators (creatorID INTEGER PRIMARY KEY, firstName TEXT, lastName TEXT);
            CREATE TABLE itemCreators (itemID INTEGER, creatorID INTEGER, orderIndex INTEGER);
            CREATE TABLE collectionItems (collectionID INTEGER, itemID INTEGER);
            CREATE TABLE itemTags (itemID INTEGER, tagID INTEGER);
            CREATE TABLE itemAttachments (itemID INTEGER, parentItemID INTEGER, contentType TEXT, path TEXT);

            INSERT INTO libraries VALUES (1, 'user'), (2, 'feed');
            INSERT INTO collections VALUES (1, 'Trajectory Planning', NULL, 1);
            INSERT INTO collections VALUES (2, 'Deleted Col', NULL, 1);
            INSERT INTO collections VALUES (3, 'Feed Col', NULL, 2);
            INSERT INTO deletedCollections VALUES (2);

            INSERT INTO tags VALUES (10, 'MPC'), (11, 'rss-only-tag');
            INSERT INTO itemTypes VALUES (1, 'journalArticle'), (2, 'attachment');

            INSERT INTO items VALUES
                (100, 1, 'REG00001', 1),
                (101, 2, 'PAPERKEY', 1),
                (200, 2, 'STND0001', 1),
                (300, 1, 'FEED0001', 2);
            INSERT INTO feedItems VALUES (300);

            INSERT INTO fields VALUES (1, 'title'), (2, 'date');
            INSERT INTO itemDataValues VALUES
                (1, 'Minimum Snap Trajectory Generation'),
                (2, '2011-05'),
                (3, 'RSS Feed Noise Article');
            INSERT INTO itemData VALUES (100, 1, 1), (100, 2, 2), (300, 1, 3);
            INSERT INTO creators VALUES (1, 'Daniel', 'Mellinger');
            INSERT INTO itemCreators VALUES (100, 1, 0);

            INSERT INTO collectionItems VALUES (1, 100), (1, 200);
            INSERT INTO itemTags VALUES (100, 10), (300, 11);
            INSERT INTO itemAttachments VALUES
                (101, 100, 'application/pdf', 'storage:paper.pdf'),
                (200, NULL, 'application/pdf', 'storage:AL_iLQR_Tutorial.pdf');
            "#,
        )
        .unwrap();
        // Keep zdb open in WAL mode while importing to simulate live running Zotero!
        let vault = PasteVault::open(dir.path().join("paste_vault")).unwrap();
        let s1 = import_zotero_data_dir_with_base(&vault, &zdir, None).unwrap();
        assert_eq!(s1.collections_imported, 1);
        assert_eq!(s1.items_imported, 2); // regular + standalone PDF; RSS feed excluded!
        assert_eq!(s1.tags_imported, 1); // only 'MPC'; 'rss-only-tag' excluded!
        assert_eq!(s1.pdfs_attached, 2);

        let items = vault.list_all_items().unwrap();
        assert_eq!(items.len(), 2);
        let standalone = items
            .iter()
            .find(|i| i.title == "AL_iLQR_Tutorial.pdf")
            .expect("standalone PDF imported");
        assert!(standalone.pdf_sha256.is_some());
        assert_eq!(standalone.collection_ids.len(), 1);

        // User stars & updates reading status inside Paste
        let reg = items
            .iter()
            .find(|i| i.title == "Minimum Snap Trajectory Generation")
            .unwrap();
        vault.set_item_starred(&reg.id, true).unwrap();
        vault
            .set_item_reading_status(&reg.id, ReadingStatus::Reading)
            .unwrap();

        // Second sync MUST be idempotent: 0 new imports, 0 updates, preserves star & status!
        let s2 = import_zotero_data_dir_with_base(&vault, &zdir, None).unwrap();
        assert_eq!(s2.collections_imported, 0);
        assert_eq!(s2.items_imported, 0);
        assert_eq!(s2.items_updated, 0);
        assert_eq!(s2.tags_imported, 0);
        assert_eq!(s2.pdfs_attached, 0);

        let items_after = vault.list_all_items().unwrap();
        assert_eq!(items_after.len(), 2);
        let reg_after = items_after.iter().find(|i| i.id == reg.id).unwrap();
        assert!(reg_after.starred);
        assert_eq!(reg_after.reading_status, ReadingStatus::Reading);

        drop(zdb);
    }
}
