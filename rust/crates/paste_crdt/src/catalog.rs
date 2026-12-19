use anyhow::{Result, anyhow};
use loro::{ExportMode, LoroDoc, LoroMap, LoroValue, TreeID, TreeParentId, VersionVector};
use paste_model::{
    Author, Collection, DocLink, FilterQuery, Item, ItemType, ReadingStatus, SmartFilter, Tag,
    now_ms, zotero_keys,
};
use std::collections::{HashMap, HashSet};

/// CRDT-backed academic library catalog.
/// Uses `LoroTree` (Moveable Tree CRDT) for Zotero-style infinite hierarchical collections,
/// and `LoroMap` join tables for many-to-many paper memberships, tags, smart filters & links.
pub struct CatalogCrdt {
    doc: LoroDoc,
}

impl Default for CatalogCrdt {
    fn default() -> Self {
        Self::new()
    }
}

impl CatalogCrdt {
    pub fn new() -> Self {
        let doc = LoroDoc::new();
        Self { doc }
    }

    pub fn with_peer_id(peer_id: u64) -> Result<Self> {
        let doc = LoroDoc::new();
        doc.set_peer_id(peer_id)
            .map_err(|e| anyhow!("failed to set peer_id: {e}"))?;
        Ok(Self { doc })
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self> {
        let doc = LoroDoc::new();
        if !bytes.is_empty() {
            doc.import(bytes)
                .map_err(|e| anyhow!("failed to import catalog crdt: {e}"))?;
        }
        Ok(Self { doc })
    }

    pub fn from_updates(updates: &[Vec<u8>]) -> Result<Self> {
        let catalog = Self::new();
        let status = catalog.doc.import_batch(updates)?;
        anyhow::ensure!(status.pending.is_none(), "云端文库缺少部分更新，请先同步");
        Ok(catalog)
    }

    pub fn import_bytes(&self, bytes: &[u8]) -> Result<()> {
        if !bytes.is_empty() {
            self.doc
                .import(bytes)
                .map_err(|e| anyhow!("failed to import catalog updates: {e}"))?;
        }
        Ok(())
    }

    pub fn export_snapshot(&self) -> Result<Vec<u8>> {
        self.doc
            .export(ExportMode::Snapshot)
            .map_err(|e| anyhow!("failed to export catalog snapshot: {e}"))
    }

    pub fn export_updates_since(&self, vv: &VersionVector) -> Result<Vec<u8>> {
        self.doc
            .export(ExportMode::updates(vv))
            .map_err(|e| anyhow!("failed to export catalog updates: {e}"))
    }

    pub fn version_vector(&self) -> VersionVector {
        self.doc.oplog_vv()
    }

    // ---- Collections (Moveable Tree CRDT) ----

    fn find_tree_id_by_col_id(&self, col_id: &str) -> Option<TreeID> {
        let tree = self.doc.get_tree("collections");
        for tid in tree.nodes() {
            if tree.is_node_deleted(&tid).unwrap_or(true) {
                continue;
            }
            if let Ok(meta) = tree.get_meta(tid) {
                if map_get_str(&meta, "id").as_deref() == Some(col_id) {
                    return Some(tid);
                }
            }
        }
        None
    }

    pub fn create_collection(
        &self,
        id: &str,
        parent_id: Option<&str>,
        name: &str,
        icon: &str,
        color: &str,
        sort_order: i32,
    ) -> Result<Collection> {
        let tree = self.doc.get_tree("collections");
        let parent = match parent_id {
            Some(pid) => {
                let ptid = self
                    .find_tree_id_by_col_id(pid)
                    .ok_or_else(|| anyhow!("parent collection not found: {pid}"))?;
                TreeParentId::Node(ptid)
            }
            None => TreeParentId::Root,
        };
        let tid = tree
            .create(parent)
            .map_err(|e| anyhow!("failed to create collection node: {e}"))?;
        let meta = tree
            .get_meta(tid)
            .map_err(|e| anyhow!("failed to get collection meta: {e}"))?;
        let ts = now_ms();
        meta.insert("id", id)?;
        meta.insert("name", name)?;
        meta.insert("icon", icon)?;
        meta.insert("color", color)?;
        meta.insert("sortOrder", sort_order as i64)?;
        meta.insert("createdAt", ts)?;
        meta.insert("updatedAt", ts)?;
        self.doc.commit();

        Ok(Collection {
            id: id.to_string(),
            parent_id: parent_id.map(str::to_string),
            name: name.to_string(),
            icon: icon.to_string(),
            color: color.to_string(),
            sort_order,
            created_at: ts,
            updated_at: ts,
        })
    }

    pub fn rename_collection(
        &self,
        col_id: &str,
        name: &str,
        icon: Option<&str>,
        color: Option<&str>,
    ) -> Result<()> {
        let tree = self.doc.get_tree("collections");
        let tid = self
            .find_tree_id_by_col_id(col_id)
            .ok_or_else(|| anyhow!("collection not found: {col_id}"))?;
        let meta = tree.get_meta(tid)?;
        meta.insert("name", name)?;
        if let Some(i) = icon {
            meta.insert("icon", i)?;
        }
        if let Some(c) = color {
            meta.insert("color", c)?;
        }
        meta.insert("updatedAt", now_ms())?;
        self.doc.commit();
        Ok(())
    }

    pub fn move_collection(&self, col_id: &str, new_parent_id: Option<&str>) -> Result<()> {
        let tree = self.doc.get_tree("collections");
        let tid = self
            .find_tree_id_by_col_id(col_id)
            .ok_or_else(|| anyhow!("collection not found: {col_id}"))?;
        let parent = match new_parent_id {
            Some(pid) => {
                let ptid = self
                    .find_tree_id_by_col_id(pid)
                    .ok_or_else(|| anyhow!("parent collection not found: {pid}"))?;
                TreeParentId::Node(ptid)
            }
            None => TreeParentId::Root,
        };
        tree.mov(tid, parent)
            .map_err(|e| anyhow!("failed to move collection: {e}"))?;
        let meta = tree.get_meta(tid)?;
        meta.insert("updatedAt", now_ms())?;
        self.doc.commit();
        Ok(())
    }

    pub fn delete_collection(&self, col_id: &str) -> Result<()> {
        let tree = self.doc.get_tree("collections");
        if let Some(tid) = self.find_tree_id_by_col_id(col_id) {
            // Zotero import identifies folders by parent and normalized name.
            // Keep that identity after removing the tree node, including on peers.
            let meta = tree.get_meta(tid)?;
            let name = map_get_str(&meta, "name").unwrap_or_default();
            let parent = match tree.parent(tid) {
                Some(TreeParentId::Node(pid)) => map_get_str(&tree.get_meta(pid)?, "id"),
                _ => None,
            };
            tree.delete(tid)
                .map_err(|e| anyhow!("failed to delete collection: {e}"))?;
            self.doc
                .get_map("removed_zotero_collections")
                .insert(&Self::collection_import_key(parent.as_deref(), &name), true)?;
            self.doc.commit();
        }
        Ok(())
    }

    fn collection_import_key(parent_id: Option<&str>, name: &str) -> String {
        format!(
            "{}:{}",
            parent_id.unwrap_or_default(),
            name.trim().to_lowercase()
        )
    }

    pub fn removed_zotero_collection(&self, parent_id: Option<&str>, name: &str) -> bool {
        self.doc
            .get_map("removed_zotero_collections")
            .get(&Self::collection_import_key(parent_id, name))
            .is_some()
    }

    pub fn list_collections(&self) -> Vec<Collection> {
        let tree = self.doc.get_tree("collections");
        let mut tid_to_col_id: HashMap<TreeID, String> = HashMap::new();
        let mut raw_nodes: Vec<(TreeID, Collection)> = Vec::new();

        for tid in tree.nodes() {
            if tree.is_node_deleted(&tid).unwrap_or(true) {
                continue;
            }
            let Ok(meta) = tree.get_meta(tid) else {
                continue;
            };
            let Some(id) = map_get_str(&meta, "id") else {
                continue;
            };
            tid_to_col_id.insert(tid, id.clone());
            raw_nodes.push((
                tid,
                Collection {
                    id,
                    parent_id: None,
                    name: map_get_str(&meta, "name").unwrap_or_else(|| "Untitled".into()),
                    icon: map_get_str(&meta, "icon").unwrap_or_else(|| "folder".into()),
                    color: map_get_str(&meta, "color").unwrap_or_else(|| "#5B6AD0".into()),
                    sort_order: map_get_i64(&meta, "sortOrder").unwrap_or(0) as i32,
                    created_at: map_get_i64(&meta, "createdAt").unwrap_or(0),
                    updated_at: map_get_i64(&meta, "updatedAt").unwrap_or(0),
                },
            ));
        }

        let mut result = Vec::with_capacity(raw_nodes.len());
        for (tid, mut col) in raw_nodes {
            if let Some(TreeParentId::Node(ptid)) = tree.parent(tid) {
                col.parent_id = tid_to_col_id.get(&ptid).cloned();
            }
            result.push(col);
        }
        result.sort_by(|a, b| a.sort_order.cmp(&b.sort_order).then(a.name.cmp(&b.name)));
        result
    }

    // ---- Literature Items ----

    pub fn upsert_item(&self, item: &Item) -> Result<()> {
        let items = self.doc.get_map("items");
        let entry = items.ensure_mergeable_map(&item.id)?;
        entry.insert("id", item.id.as_str())?;
        match &item.pdf_sha256 {
            Some(sha) => entry.insert("pdfSha256", sha.as_str())?,
            None => entry.insert("pdfSha256", LoroValue::Null)?,
        }
        entry.insert("pageCount", item.page_count as i64)?;
        entry.insert("citekey", item.citekey.as_str())?;
        entry.insert("itemType", item.item_type.as_str())?;
        entry.insert("title", item.title.as_str())?;
        entry.insert("authorsJson", serde_json::to_string(&item.authors)?)?;
        match item.year {
            Some(y) => entry.insert("year", y as i64)?,
            None => entry.insert("year", LoroValue::Null)?,
        }
        entry.insert("venue", item.venue.as_str())?;
        match &item.doi {
            Some(d) => entry.insert("doi", d.as_str())?,
            None => entry.insert("doi", LoroValue::Null)?,
        }
        match &item.arxiv_id {
            Some(a) => entry.insert("arxivId", a.as_str())?,
            None => entry.insert("arxivId", LoroValue::Null)?,
        }
        entry.insert("abstractText", item.abstract_text.as_str())?;
        match &item.url {
            Some(u) => entry.insert("url", u.as_str())?,
            None => entry.insert("url", LoroValue::Null)?,
        }
        entry.insert("readingStatus", item.reading_status.as_str())?;
        entry.insert("starred", item.starred)?;
        entry.insert("rating", item.rating as i64)?;
        entry.insert("extraBibtex", item.extra_bibtex.as_str())?;
        entry.insert("createdAt", item.created_at)?;
        entry.insert("updatedAt", now_ms())?;
        entry.insert("deleted", item.deleted)?;

        // Seed new relationships only. Metadata saves may carry stale IDs.
        // Only set_item_collection / set_item_tag can re-enable a removed link.
        for col_id in &item.collection_ids {
            if self.collection_membership(&item.id, col_id).is_none() {
                self.set_item_collection_uncommitted(&item.id, col_id, true)?;
            }
        }
        for tag_id in &item.tag_ids {
            if self.tag_membership(&item.id, tag_id).is_none() {
                self.set_item_tag_uncommitted(&item.id, tag_id, true)?;
            }
        }

        self.doc.commit();
        Ok(())
    }

    pub fn set_item_reading_status(&self, item_id: &str, status: ReadingStatus) -> Result<()> {
        let items = self.doc.get_map("items");
        let entry = items.ensure_mergeable_map(item_id)?;
        entry.insert("readingStatus", status.as_str())?;
        entry.insert("updatedAt", now_ms())?;
        self.doc.commit();
        Ok(())
    }

    pub fn set_item_starred(&self, item_id: &str, starred: bool) -> Result<()> {
        let items = self.doc.get_map("items");
        let entry = items.ensure_mergeable_map(item_id)?;
        entry.insert("starred", starred)?;
        entry.insert("updatedAt", now_ms())?;
        self.doc.commit();
        Ok(())
    }

    pub fn soft_delete_item(&self, item_id: &str) -> Result<()> {
        let items = self.doc.get_map("items");
        let entry = items.ensure_mergeable_map(item_id)?;
        entry.insert("deleted", true)?;
        entry.insert("updatedAt", now_ms())?;
        self.doc.commit();
        Ok(())
    }

    pub fn restore_item(&self, item_id: &str) -> Result<()> {
        let items = self.doc.get_map("items");
        let entry = items.ensure_mergeable_map(item_id)?;
        entry.insert("deleted", false)?;
        entry.insert("updatedAt", now_ms())?;
        self.doc.commit();
        Ok(())
    }

    pub fn hard_delete_item(&self, item_id: &str) -> Result<()> {
        let items = self.doc.get_map("items");
        // The next startup import still sees the original Zotero record. Keep
        // only its source keys so it cannot recreate a purged item on sync.
        if let Some(LoroValue::Map(entry)) = items.get(item_id).map(|v| v.get_deep_value()) {
            let extra = val_str(entry.get("extraBibtex")).unwrap_or_default();
            for key in zotero_keys(&extra) {
                self.doc.get_map("purged_zotero_keys").insert(key, true)?;
            }
        }
        items.delete(item_id)?;
        self.doc.commit();
        Ok(())
    }

    pub fn purged_zotero_keys(&self) -> HashSet<String> {
        match self.doc.get_map("purged_zotero_keys").get_deep_value() {
            LoroValue::Map(keys) => keys.keys().cloned().collect(),
            _ => HashSet::new(),
        }
    }

    // ---- Many-to-Many Collection Memberships ("一文多归属") ----

    /// None means unseen. Some(false) is an explicit removal, preserved in the CRDT.
    pub fn collection_membership(&self, item_id: &str, collection_id: &str) -> Option<bool> {
        let map = self.doc.get_map("collection_items");
        map_get_bool(&map, &format!("{collection_id}:{item_id}"))
    }

    fn set_item_collection_uncommitted(
        &self,
        item_id: &str,
        collection_id: &str,
        member: bool,
    ) -> Result<()> {
        let map = self.doc.get_map("collection_items");
        let key = format!("{collection_id}:{item_id}");
        map.insert(&key, member)?;
        Ok(())
    }

    pub fn set_item_collection(
        &self,
        item_id: &str,
        collection_id: &str,
        member: bool,
    ) -> Result<()> {
        self.set_item_collection_uncommitted(item_id, collection_id, member)?;
        self.doc.commit();
        Ok(())
    }

    pub fn list_collection_memberships(&self) -> Vec<(String, String)> {
        let map = self.doc.get_map("collection_items");
        let mut pairs = Vec::new();
        if let LoroValue::Map(m) = map.get_deep_value() {
            for (k, v) in m.iter() {
                if matches!(v, LoroValue::Bool(true)) {
                    if let Some((col_id, item_id)) = k.split_once(':') {
                        pairs.push((col_id.to_string(), item_id.to_string()));
                    }
                }
            }
        }
        pairs
    }

    // ---- Tags ----

    pub fn upsert_tag(&self, tag: &Tag) -> Result<()> {
        self.write_tag(tag, true)
    }

    pub fn import_zotero_tag(&self, tag: &Tag) -> Result<()> {
        self.write_tag(tag, false)
    }

    fn write_tag(&self, tag: &Tag, manual: bool) -> Result<()> {
        let tags = self.doc.get_map("tags");
        let entry = tags.ensure_mergeable_map(&tag.id)?;
        entry.insert("id", tag.id.as_str())?;
        entry.insert("name", tag.name.as_str())?;
        entry.insert("color", tag.color.as_str())?;
        entry.insert("manual", manual)?;
        self.doc.commit();
        Ok(())
    }

    pub fn delete_tag(&self, tag_id: &str) -> Result<()> {
        let tags = self.doc.get_map("tags");
        if let Some(LoroValue::Map(tag)) = tags.get(tag_id).map(|v| v.get_deep_value()) {
            if let Some(name) = val_str(tag.get("name")) {
                // Zotero tags are matched by name and would get a new ID on every import.
                self.doc
                    .get_map("removed_zotero_tags")
                    .insert(&name.trim().to_lowercase(), true)?;
            }
        }
        tags.delete(tag_id)?;
        self.doc.commit();
        Ok(())
    }

    pub fn removed_zotero_tag(&self, name: &str) -> bool {
        self.doc
            .get_map("removed_zotero_tags")
            .get(&name.trim().to_lowercase())
            .is_some()
    }

    pub fn tag_membership(&self, item_id: &str, tag_id: &str) -> Option<bool> {
        let map = self.doc.get_map("item_tags");
        map_get_bool(&map, &format!("{item_id}:{tag_id}"))
    }

    fn set_item_tag_uncommitted(&self, item_id: &str, tag_id: &str, attached: bool) -> Result<()> {
        let map = self.doc.get_map("item_tags");
        let key = format!("{item_id}:{tag_id}");
        map.insert(&key, attached)?;
        Ok(())
    }

    pub fn set_item_tag(&self, item_id: &str, tag_id: &str, attached: bool) -> Result<()> {
        self.set_item_tag_uncommitted(item_id, tag_id, attached)?;
        self.doc.commit();
        Ok(())
    }

    pub fn list_tags(&self) -> Vec<Tag> {
        let tags = self.doc.get_map("tags");
        let removed = self.doc.get_map("removed_zotero_tags");
        let mut out = Vec::new();
        if let LoroValue::Map(m) = tags.get_deep_value() {
            for (k, v) in m.iter() {
                if let LoroValue::Map(tmap) = v {
                    let id = val_str(tmap.get("id")).unwrap_or_else(|| k.clone());
                    let name = val_str(tmap.get("name")).unwrap_or_default();
                    // Offline imports (including older snapshots) can assign
                    // another ID to a removed name. Keep explicit user tags.
                    if val_bool(tmap.get("manual")) != Some(true)
                        && removed.get(&name.trim().to_lowercase()).is_some()
                    {
                        continue;
                    }
                    out.push(Tag {
                        id,
                        name,
                        color: val_str(tmap.get("color")).unwrap_or_else(|| "#64748B".into()),
                    });
                }
            }
        }
        out.sort_by(|a, b| a.name.cmp(&b.name));
        out
    }

    pub fn list_item_tags(&self) -> Vec<(String, String)> {
        let map = self.doc.get_map("item_tags");
        let mut pairs = Vec::new();
        if let LoroValue::Map(m) = map.get_deep_value() {
            for (k, v) in m.iter() {
                if matches!(v, LoroValue::Bool(true)) {
                    if let Some((item_id, tag_id)) = k.split_once(':') {
                        pairs.push((item_id.to_string(), tag_id.to_string()));
                    }
                }
            }
        }
        pairs
    }

    // ---- Smart Filters (Saved Searches) ----

    pub fn upsert_smart_filter(&self, filter: &SmartFilter) -> Result<()> {
        let map = self.doc.get_map("smart_filters");
        let entry = map.ensure_mergeable_map(&filter.id)?;
        entry.insert("id", filter.id.as_str())?;
        entry.insert("name", filter.name.as_str())?;
        entry.insert("icon", filter.icon.as_str())?;
        entry.insert("queryJson", serde_json::to_string(&filter.query)?)?;
        entry.insert("sortOrder", filter.sort_order as i64)?;
        self.doc.commit();
        Ok(())
    }

    pub fn delete_smart_filter(&self, filter_id: &str) -> Result<()> {
        let map = self.doc.get_map("smart_filters");
        map.delete(filter_id)?;
        self.doc.commit();
        Ok(())
    }

    pub fn list_smart_filters(&self) -> Vec<SmartFilter> {
        let map = self.doc.get_map("smart_filters");
        let mut out = Vec::new();
        if let LoroValue::Map(m) = map.get_deep_value() {
            for (k, v) in m.iter() {
                if let LoroValue::Map(fm) = v {
                    let query: FilterQuery = val_str(fm.get("queryJson"))
                        .and_then(|s| serde_json::from_str(&s).ok())
                        .unwrap_or_default();
                    out.push(SmartFilter {
                        id: val_str(fm.get("id")).unwrap_or_else(|| k.clone()),
                        name: val_str(fm.get("name")).unwrap_or_default(),
                        icon: val_str(fm.get("icon")).unwrap_or_else(|| "filter".into()),
                        query,
                        sort_order: val_i64(fm.get("sortOrder")).unwrap_or(0) as i32,
                    });
                }
            }
        }
        out.sort_by(|a, b| a.sort_order.cmp(&b.sort_order).then(a.name.cmp(&b.name)));
        out
    }

    // ---- Cross-Document Bidirectional Links ----

    pub fn upsert_doc_link(&self, link: &DocLink) -> Result<()> {
        let map = self.doc.get_map("doc_links");
        let entry = map.ensure_mergeable_map(&link.id)?;
        entry.insert("id", link.id.as_str())?;
        entry.insert("srcItemId", link.src_item_id.as_str())?;
        match &link.src_block_id {
            Some(b) => entry.insert("srcBlockId", b.as_str())?,
            None => entry.insert("srcBlockId", LoroValue::Null)?,
        }
        entry.insert("dstItemId", link.dst_item_id.as_str())?;
        match link.dst_page {
            Some(p) => entry.insert("dstPage", p as i64)?,
            None => entry.insert("dstPage", LoroValue::Null)?,
        }
        entry.insert("label", link.label.as_str())?;
        entry.insert("createdAt", link.created_at)?;
        self.doc.commit();
        Ok(())
    }

    pub fn delete_doc_link(&self, link_id: &str) -> Result<()> {
        let map = self.doc.get_map("doc_links");
        map.delete(link_id)?;
        self.doc.commit();
        Ok(())
    }

    pub fn list_doc_links(&self) -> Vec<DocLink> {
        let map = self.doc.get_map("doc_links");
        let mut out = Vec::new();
        if let LoroValue::Map(m) = map.get_deep_value() {
            for (k, v) in m.iter() {
                if let LoroValue::Map(lm) = v {
                    out.push(DocLink {
                        id: val_str(lm.get("id")).unwrap_or_else(|| k.clone()),
                        src_item_id: val_str(lm.get("srcItemId")).unwrap_or_default(),
                        src_block_id: val_str(lm.get("srcBlockId")),
                        dst_item_id: val_str(lm.get("dstItemId")).unwrap_or_default(),
                        dst_page: val_i64(lm.get("dstPage")).map(|p| p as u32),
                        label: val_str(lm.get("label")).unwrap_or_default(),
                        created_at: val_i64(lm.get("createdAt")).unwrap_or(0),
                    });
                }
            }
        }
        out
    }

    // ---- Materialize Full Items Snapshot ----

    pub fn list_items(&self) -> Result<Vec<Item>> {
        let active_cols: HashSet<String> = self
            .list_collections()
            .into_iter()
            .map(|c| c.id)
            .collect();
        let active_tags: HashSet<String> = self.list_tags().into_iter().map(|t| t.id).collect();

        let mut col_by_item: HashMap<String, Vec<String>> = HashMap::new();
        for (col_id, item_id) in self.list_collection_memberships() {
            if active_cols.contains(&col_id) {
                col_by_item.entry(item_id).or_default().push(col_id);
            }
        }
        let mut tag_by_item: HashMap<String, Vec<String>> = HashMap::new();
        for (item_id, tag_id) in self.list_item_tags() {
            if active_tags.contains(&tag_id) {
                tag_by_item.entry(item_id).or_default().push(tag_id);
            }
        }

        let items = self.doc.get_map("items");
        let mut out = Vec::new();
        if let LoroValue::Map(m) = items.get_deep_value() {
            for (k, v) in m.iter() {
                let LoroValue::Map(im) = v else { continue };
                let id = val_str(im.get("id")).unwrap_or_else(|| k.clone());
                let authors: Vec<Author> = val_str(im.get("authorsJson"))
                    .and_then(|s| serde_json::from_str(&s).ok())
                    .unwrap_or_default();
                let mut col_ids = col_by_item.remove(&id).unwrap_or_default();
                col_ids.sort();
                let mut tag_ids = tag_by_item.remove(&id).unwrap_or_default();
                tag_ids.sort();

                out.push(Item {
                    id,
                    pdf_sha256: val_str(im.get("pdfSha256")),
                    page_count: val_i64(im.get("pageCount")).unwrap_or(0).max(0) as u32,
                    citekey: val_str(im.get("citekey")).unwrap_or_default(),
                    item_type: ItemType::from_str_lossy(
                        &val_str(im.get("itemType")).unwrap_or_default(),
                    ),
                    title: val_str(im.get("title")).unwrap_or_default(),
                    authors,
                    year: val_i64(im.get("year")).map(|y| y as i32),
                    venue: val_str(im.get("venue")).unwrap_or_default(),
                    doi: val_str(im.get("doi")),
                    arxiv_id: val_str(im.get("arxivId")),
                    abstract_text: val_str(im.get("abstractText")).unwrap_or_default(),
                    url: val_str(im.get("url")),
                    reading_status: ReadingStatus::from_str_lossy(
                        &val_str(im.get("readingStatus")).unwrap_or_default(),
                    ),
                    starred: val_bool(im.get("starred")).unwrap_or(false),
                    rating: val_i64(im.get("rating")).unwrap_or(0).clamp(0, 5) as u8,
                    extra_bibtex: val_str(im.get("extraBibtex")).unwrap_or_default(),
                    created_at: val_i64(im.get("createdAt")).unwrap_or(0),
                    updated_at: val_i64(im.get("updatedAt")).unwrap_or(0),
                    deleted: val_bool(im.get("deleted")).unwrap_or(false),
                    collection_ids: col_ids,
                    tag_ids,
                });
            }
        }
        out.sort_by(|a, b| b.updated_at.cmp(&a.updated_at));
        Ok(out)
    }
}

fn map_get_bool(map: &LoroMap, key: &str) -> Option<bool> {
    map.get(key)
        .and_then(|v| v.into_value().ok())
        .and_then(|v| val_bool(Some(&v)))
}

pub(crate) fn map_get_str(map: &LoroMap, key: &str) -> Option<String> {
    map.get(key)
        .and_then(|v| v.into_value().ok())
        .and_then(|v| val_str(Some(&v)))
}

pub(crate) fn map_get_i64(map: &LoroMap, key: &str) -> Option<i64> {
    map.get(key)
        .and_then(|v| v.into_value().ok())
        .and_then(|v| val_i64(Some(&v)))
}

pub(crate) fn val_str(v: Option<&LoroValue>) -> Option<String> {
    match v {
        Some(LoroValue::String(s)) => Some(s.to_string()),
        _ => None,
    }
}

pub(crate) fn val_i64(v: Option<&LoroValue>) -> Option<i64> {
    match v {
        Some(LoroValue::I64(n)) => Some(*n),
        Some(LoroValue::Double(f)) => Some(*f as i64),
        _ => None,
    }
}

pub(crate) fn val_f32(v: Option<&LoroValue>) -> Option<f32> {
    match v {
        Some(LoroValue::Double(f)) => Some(*f as f32),
        Some(LoroValue::I64(n)) => Some(*n as f32),
        _ => None,
    }
}

pub(crate) fn val_bool(v: Option<&LoroValue>) -> Option<bool> {
    match v {
        Some(LoroValue::Bool(b)) => Some(*b),
        _ => None,
    }
}

pub(crate) fn val_bytes(v: Option<&LoroValue>) -> Option<Vec<u8>> {
    match v {
        Some(LoroValue::Binary(b)) => Some(b.to_vec()),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn multi_device_concurrent_collection_tree_and_many_to_many_merge() {
        // Desktop creates root collections and imports a paper
        let desktop = CatalogCrdt::with_peer_id(1).unwrap();
        desktop
            .create_collection("c_ml", None, "Machine Learning", "brain", "#4F46E5", 0)
            .unwrap();
        desktop
            .create_collection("c_sys", None, "Systems", "cpu", "#059669", 1)
            .unwrap();
        desktop
            .create_collection(
                "c_diff",
                Some("c_ml"),
                "Diffusion Models",
                "sparkles",
                "#7C3AED",
                0,
            )
            .unwrap();

        let mut paper = Item::new("p1".into(), "Denoising Diffusion Probabilistic Models".into());
        paper.year = Some(2020);
        paper.pdf_sha256 = Some("deadbeef".into());
        desktop.upsert_item(&paper).unwrap();
        desktop.set_item_collection("p1", "c_diff", true).unwrap();

        let initial_snap = desktop.export_snapshot().unwrap();

        // Phone and Tablet sync from initial snapshot, then go OFFLINE
        let phone = CatalogCrdt::with_peer_id(2).unwrap();
        phone.import_bytes(&initial_snap).unwrap();

        let tablet = CatalogCrdt::with_peer_id(3).unwrap();
        tablet.import_bytes(&initial_snap).unwrap();

        let vv_phone_base = phone.version_vector();
        let vv_tablet_base = tablet.version_vector();
        let vv_desk_base = desktop.version_vector();

        // Offline concurrent edits across 3 devices:
        // 1. Desktop moves c_diff under c_sys (tree move!)
        desktop.move_collection("c_diff", Some("c_sys")).unwrap();
        // 2. Phone renames c_diff AND adds paper p1 to c_ml too (many-to-many!) + stars p1
        phone
            .rename_collection("c_diff", "Diffusion & Flow Matching", None, None)
            .unwrap();
        phone.set_item_collection("p1", "c_ml", true).unwrap();
        phone.set_item_starred("p1", true).unwrap();
        // 3. Tablet sets reading status, attaches a tag and recolors the same folder.
        tablet
            .upsert_tag(&Tag {
                id: "t_math".into(),
                name: "Heavy Math".into(),
                color: "#D97706".into(),
            })
            .unwrap();
        tablet.set_item_tag("p1", "t_math", true).unwrap();
        tablet
            .set_item_reading_status("p1", ReadingStatus::Reproducing)
            .unwrap();
        tablet
            .rename_collection("c_diff", "Diffusion Models", None, Some("#047857"))
            .unwrap();

        // Append-only delta exchange (no file overwrites!)
        let d_desk = desktop.export_updates_since(&vv_desk_base).unwrap();
        let d_phone = phone.export_updates_since(&vv_phone_base).unwrap();
        let d_tablet = tablet.export_updates_since(&vv_tablet_base).unwrap();

        for dev in [&desktop, &phone, &tablet] {
            dev.import_bytes(&d_desk).unwrap();
            dev.import_bytes(&d_phone).unwrap();
            dev.import_bytes(&d_tablet).unwrap();
        }

        // All 3 devices converge to the exact same state without losing any edit!
        for dev in [&desktop, &phone, &tablet] {
            let cols = dev.list_collections();
            let c_diff = cols.iter().find(|c| c.id == "c_diff").unwrap();
            assert_eq!(c_diff.parent_id.as_deref(), Some("c_sys"));
            assert_eq!(c_diff.name, "Diffusion & Flow Matching");
            assert_eq!(c_diff.color, "#047857");

            let items = dev.list_items().unwrap();
            let p1 = items.iter().find(|i| i.id == "p1").unwrap();
            assert!(p1.starred);
            assert_eq!(p1.reading_status, ReadingStatus::Reproducing);
            assert_eq!(p1.collection_ids, vec!["c_diff", "c_ml"]);
            assert_eq!(p1.tag_ids, vec!["t_math"]);
            assert_eq!(p1.pdf_sha256.as_deref(), Some("deadbeef"));
        }
    }
}
