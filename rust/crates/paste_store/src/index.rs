use anyhow::Result;
use paste_model::{
    CanvasState, Collection, CollectionTreeNode, DocLink, FilterQuery, Item, NoteBlock, SearchHit, SmartFilter,
    Tag,
};
use rusqlite::{Connection, params};
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::{Arc, OnceLock};

pub mod citations;

/// Materialized local SQLite + FTS5 projection cache.
/// Never synced directly to cloud; deterministically rebuilt from CRDT state.
pub struct IndexDb {
    conn: Connection,
    citation_catalog: Arc<OnceLock<citations::Catalog>>,
    // Only edited documents need a map from original PDF to visible page numbers.
    pdf_positions: HashMap<String, HashMap<u32, Vec<u32>>>,
}

impl IndexDb {
    pub fn open(path: impl AsRef<Path>) -> Result<Self> {
        let conn = Connection::open(path)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        let mut db = Self {
            conn,
            citation_catalog: Default::default(),
            pdf_positions: HashMap::new(),
        };
        db.migrate()?;
        Ok(db)
    }

    fn migrate(&mut self) -> Result<()> {
        let tx = self
            .conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        // Note IDs are keys in a single canvas, not in the entire vault. Older
        // databases made block_id alone the primary key, so two independent
        // canvases (e.g. two demo papers) could stop a sync halfway through.
        let legacy_notes: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_table_info('notes_index')
                           WHERE name = 'item_id' AND pk = 0)",
            [],
            |row| row.get(0),
        )?;
        if legacy_notes {
            tx.execute_batch("ALTER TABLE notes_index RENAME TO notes_index_legacy;")?;
        }
        tx.execute_batch(
            r#"
            CREATE TABLE IF NOT EXISTS collections (
                id TEXT PRIMARY KEY,
                parent_id TEXT,
                name TEXT NOT NULL,
                icon TEXT NOT NULL,
                color TEXT NOT NULL,
                sort_order INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL DEFAULT 0,
                updated_at INTEGER NOT NULL DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS items (
                id TEXT PRIMARY KEY,
                pdf_sha256 TEXT,
                page_count INTEGER NOT NULL DEFAULT 0,
                citekey TEXT NOT NULL DEFAULT '',
                item_type TEXT NOT NULL DEFAULT 'article',
                title TEXT NOT NULL,
                authors_json TEXT NOT NULL DEFAULT '[]',
                authors_text TEXT NOT NULL DEFAULT '',
                year INTEGER,
                venue TEXT NOT NULL DEFAULT '',
                doi TEXT,
                arxiv_id TEXT,
                abstract_text TEXT NOT NULL DEFAULT '',
                url TEXT,
                reading_status TEXT NOT NULL DEFAULT 'unread',
                starred INTEGER NOT NULL DEFAULT 0,
                rating INTEGER NOT NULL DEFAULT 0,
                extra_bibtex TEXT NOT NULL DEFAULT '',
                created_at INTEGER NOT NULL DEFAULT 0,
                updated_at INTEGER NOT NULL DEFAULT 0,
                deleted INTEGER NOT NULL DEFAULT 0
            );

            CREATE INDEX IF NOT EXISTS idx_items_pdf_sha ON items(pdf_sha256)
                WHERE pdf_sha256 IS NOT NULL;

            CREATE TABLE IF NOT EXISTS collection_items (
                collection_id TEXT NOT NULL,
                item_id TEXT NOT NULL,
                PRIMARY KEY (collection_id, item_id)
            );
            CREATE INDEX IF NOT EXISTS idx_col_items_item ON collection_items(item_id);

            CREATE TABLE IF NOT EXISTS tags (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                color TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS item_tags (
                item_id TEXT NOT NULL,
                tag_id TEXT NOT NULL,
                PRIMARY KEY (item_id, tag_id)
            );
            CREATE INDEX IF NOT EXISTS idx_item_tags_tag ON item_tags(tag_id);

            CREATE TABLE IF NOT EXISTS smart_filters (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                icon TEXT NOT NULL,
                query_json TEXT NOT NULL,
                sort_order INTEGER NOT NULL DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS doc_links (
                id TEXT PRIMARY KEY,
                src_item_id TEXT NOT NULL,
                src_block_id TEXT,
                dst_item_id TEXT NOT NULL,
                dst_page INTEGER,
                label TEXT NOT NULL DEFAULT '',
                created_at INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_doc_links_src ON doc_links(src_item_id);
            CREATE INDEX IF NOT EXISTS idx_doc_links_dst ON doc_links(dst_item_id);

            CREATE TABLE IF NOT EXISTS notes_index (
                item_id TEXT NOT NULL,
                block_id TEXT NOT NULL,
                page_index INTEGER NOT NULL,
                format TEXT NOT NULL,
                content TEXT NOT NULL,
                updated_at INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (item_id, block_id)
            );

            CREATE TABLE IF NOT EXISTS pdf_text_pages (
                item_id TEXT NOT NULL,
                page_index INTEGER NOT NULL,
                text_content TEXT NOT NULL,
                PRIMARY KEY (item_id, page_index)
            );

            -- Immutable PDF content is reusable when the library's metadata changes.
            CREATE TABLE IF NOT EXISTS pdf_bibliographies (
                sha256 TEXT PRIMARY KEY,
                body TEXT NOT NULL
            );

            -- FTS5 virtual tables (trigram supports seamless Chinese + English substring matching)
            CREATE VIRTUAL TABLE IF NOT EXISTS fts_library USING fts5(
                item_id UNINDEXED,
                title,
                authors,
                venue,
                citekey,
                abstract_text,
                tags_text,
                tokenize='trigram'
            );

            CREATE VIRTUAL TABLE IF NOT EXISTS fts_notes USING fts5(
                block_id UNINDEXED,
                item_id UNINDEXED,
                page_index UNINDEXED,
                content,
                tokenize='trigram'
            );

            CREATE VIRTUAL TABLE IF NOT EXISTS fts_pdf_text USING fts5(
                item_id UNINDEXED,
                page_index UNINDEXED,
                text_content,
                tokenize='trigram'
            );

            -- Device-local reading order. This survives rebuilding the catalog.
            CREATE TABLE IF NOT EXISTS recent_reads (
                visit INTEGER PRIMARY KEY,
                item_id TEXT NOT NULL UNIQUE
            );

            -- Local-only multi-device sync watermarks & remote caches (never synced remotely)
            CREATE TABLE IF NOT EXISTS sync_doc_state (
                doc_key TEXT PRIMARY KEY,
                pushed_vv BLOB NOT NULL,
                next_seq INTEGER NOT NULL DEFAULT 1,
                updated_at INTEGER NOT NULL DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS sync_seen_files (
                rel_path TEXT PRIMARY KEY,
                applied_at INTEGER NOT NULL DEFAULT 0
            );

            CREATE TABLE IF NOT EXISTS sync_kv (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS sync_drive_folders (
                rel_dir TEXT PRIMARY KEY,
                folder_id TEXT NOT NULL
            );
            "#,
        )?;
        if legacy_notes {
            // Copy by name. FTS5 already stores both IDs and sync watermarks
            // must survive the upgrade so an interrupted pull can resume.
            tx.execute_batch(
                "INSERT INTO notes_index (item_id, block_id, page_index, format, content, updated_at)
                 SELECT item_id, block_id, page_index, format, content, updated_at FROM notes_index_legacy;
                 DROP TABLE notes_index_legacy;",
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    /// Rebuild relational + FTS5 catalog projection from CRDT state inside one fast transaction.
    pub fn rebuild_catalog(
        &mut self,
        collections: &[Collection],
        items: &[Item],
        tags: &[Tag],
        smart_filters: &[SmartFilter],
        doc_links: &[DocLink],
    ) -> Result<()> {
        let tag_names: HashMap<&str, &str> = tags
            .iter()
            .map(|t| (t.id.as_str(), t.name.as_str()))
            .collect();

        let tx = self.conn.transaction()?;
        tx.execute_batch(
            r#"
            DELETE FROM collections;
            DELETE FROM items;
            DELETE FROM collection_items;
            DELETE FROM tags;
            DELETE FROM item_tags;
            DELETE FROM smart_filters;
            DELETE FROM doc_links;
            DELETE FROM fts_library;
            "#,
        )?;

        {
            let mut stmt = tx.prepare(
                "INSERT INTO collections (id, parent_id, name, icon, color, sort_order, created_at, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            )?;
            for c in collections {
                stmt.execute(params![
                    c.id,
                    c.parent_id,
                    c.name,
                    c.icon,
                    c.color,
                    c.sort_order,
                    c.created_at,
                    c.updated_at
                ])?;
            }
        }

        {
            let mut stmt = tx.prepare("INSERT INTO tags (id, name, color) VALUES (?1, ?2, ?3)")?;
            for t in tags {
                stmt.execute(params![t.id, t.name, t.color])?;
            }
        }

        {
            let mut stmt = tx.prepare(
                "INSERT INTO smart_filters (id, name, icon, query_json, sort_order) VALUES (?1, ?2, ?3, ?4, ?5)",
            )?;
            for f in smart_filters {
                stmt.execute(params![
                    f.id,
                    f.name,
                    f.icon,
                    serde_json::to_string(&f.query)?,
                    f.sort_order
                ])?;
            }
        }

        {
            let mut stmt = tx.prepare(
                "INSERT INTO doc_links (id, src_item_id, src_block_id, dst_item_id, dst_page, label, created_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            )?;
            for l in doc_links {
                stmt.execute(params![
                    l.id,
                    l.src_item_id,
                    l.src_block_id,
                    l.dst_item_id,
                    l.dst_page.map(|p| p as i64),
                    l.label,
                    l.created_at
                ])?;
            }
        }

        {
            let mut item_stmt = tx.prepare(
                "INSERT INTO items (
                    id, pdf_sha256, page_count, citekey, item_type, title,
                    authors_json, authors_text, year, venue, doi, arxiv_id,
                    abstract_text, url, reading_status, starred, rating,
                    extra_bibtex, created_at, updated_at, deleted
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21)",
            )?;
            let mut col_stmt = tx.prepare(
                "INSERT OR IGNORE INTO collection_items (collection_id, item_id) VALUES (?1, ?2)",
            )?;
            let mut tag_stmt =
                tx.prepare("INSERT OR IGNORE INTO item_tags (item_id, tag_id) VALUES (?1, ?2)")?;
            let mut fts_stmt = tx.prepare(
                "INSERT INTO fts_library (item_id, title, authors, venue, citekey, abstract_text, tags_text)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            )?;

            for item in items {
                let authors_json = serde_json::to_string(&item.authors)?;
                let authors_text = item
                    .authors
                    .iter()
                    .map(|a| a.display_name())
                    .collect::<Vec<_>>()
                    .join(", ");
                item_stmt.execute(params![
                    item.id,
                    item.pdf_sha256,
                    item.page_count as i64,
                    item.citekey,
                    item.item_type.as_str(),
                    item.title,
                    authors_json,
                    authors_text,
                    item.year,
                    item.venue,
                    item.doi,
                    item.arxiv_id,
                    item.abstract_text,
                    item.url,
                    item.reading_status.as_str(),
                    if item.starred { 1 } else { 0 },
                    item.rating as i64,
                    item.extra_bibtex,
                    item.created_at,
                    item.updated_at,
                    if item.deleted { 1 } else { 0 }
                ])?;

                if !item.deleted {
                    for cid in &item.collection_ids {
                        col_stmt.execute(params![cid, item.id])?;
                    }
                    let mut t_names = Vec::new();
                    for tid in &item.tag_ids {
                        tag_stmt.execute(params![item.id, tid])?;
                        if let Some(name) = tag_names.get(tid.as_str()) {
                            t_names.push(*name);
                        }
                    }
                    fts_stmt.execute(params![
                        item.id,
                        item.title,
                        authors_text,
                        item.venue,
                        item.citekey,
                        item.abstract_text,
                        t_names.join(" ")
                    ])?;
                }
            }
        }

        // Keep visits for items in the trash, but forget permanently removed IDs.
        tx.execute("DELETE FROM recent_reads WHERE item_id NOT IN (SELECT id FROM items)", [])?;
        tx.execute(
            "DELETE FROM pdf_bibliographies WHERE sha256 NOT IN
             (SELECT pdf_sha256 FROM items WHERE pdf_sha256 IS NOT NULL)",
            [],
        )?;
        tx.commit()?;
        self.citation_catalog = Default::default();
        Ok(())
    }

    pub fn record_read(&self, item_id: &str) -> Result<()> {
        // SQLite assigns a new integer key even for two visits in the same
        // millisecond. Revisiting an item moves its single entry to the front.
        self.conn.execute(
            "INSERT OR REPLACE INTO recent_reads(item_id)
             SELECT id FROM items WHERE id = ?1 AND deleted = 0",
            [item_id],
        )?;
        Ok(())
    }

    pub fn recent_item_ids(&self) -> Result<Vec<String>> {
        let mut stmt = self.conn.prepare(
            "SELECT r.item_id FROM recent_reads r JOIN items i ON i.id = r.item_id
             WHERE i.deleted = 0 ORDER BY r.visit DESC LIMIT 50",
        )?;
        let rows = stmt.query_map([], |row| row.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn reindex_canvas(&mut self, state: &CanvasState) -> Result<()> {
        self.reindex_item_notes(&state.item_id, &state.notes)?;
        if state.pages.is_empty() {
            self.pdf_positions.remove(&state.item_id);
        } else {
            let mut positions = HashMap::<u32, Vec<u32>>::new();
            for (i, page) in state.pages.iter().enumerate() {
                if !page.is_blank {
                    positions.entry(page.source_index).or_default().push(i as u32);
                }
            }
            self.pdf_positions.insert(state.item_id.clone(), positions);
        }
        Ok(())
    }

    pub fn reindex_item_notes(&mut self, item_id: &str, notes: &[NoteBlock]) -> Result<()> {
        let tx = self.conn.transaction()?;
        tx.execute("DELETE FROM notes_index WHERE item_id = ?1", params![item_id])?;
        tx.execute("DELETE FROM fts_notes WHERE item_id = ?1", params![item_id])?;

        {
            let mut stmt = tx.prepare(
                "INSERT INTO notes_index (block_id, item_id, page_index, format, content, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            )?;
            let mut fts = tx.prepare(
                "INSERT INTO fts_notes (block_id, item_id, page_index, content)
                 VALUES (?1, ?2, ?3, ?4)",
            )?;
            for n in notes {
                let fmt = match n.format {
                    paste_model::NoteFormat::Typst => "typst",
                    paste_model::NoteFormat::Markdown => "markdown",
                };
                stmt.execute(params![
                    n.id,
                    item_id,
                    n.anchor.page_index as i64,
                    fmt,
                    n.content,
                    n.updated_at
                ])?;
                fts.execute(params![
                    n.id,
                    item_id,
                    n.anchor.page_index as i64,
                    n.content
                ])?;
            }
        }

        tx.commit()?;
        Ok(())
    }

    pub fn index_pdf_page_text(
        &mut self,
        item_id: &str,
        page_index: u32,
        text: &str,
    ) -> Result<()> {
        let tx = self.conn.transaction()?;
        tx.execute(
            "INSERT OR REPLACE INTO pdf_text_pages (item_id, page_index, text_content) VALUES (?1, ?2, ?3)",
            params![item_id, page_index as i64, text],
        )?;
        tx.execute(
            "DELETE FROM fts_pdf_text WHERE item_id = ?1 AND page_index = ?2",
            params![item_id, page_index as i64],
        )?;
        tx.execute(
            "INSERT INTO fts_pdf_text (item_id, page_index, text_content) VALUES (?1, ?2, ?3)",
            params![item_id, page_index as i64, text],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn build_collection_tree(&self) -> Result<Vec<CollectionTreeNode>> {
        let mut stmt = self.conn.prepare(
            "SELECT id, parent_id, name, icon, color, sort_order, created_at, updated_at
             FROM collections ORDER BY sort_order ASC, name ASC",
        )?;
        let cols: Vec<Collection> = stmt
            .query_map([], |row| {
                Ok(Collection {
                    id: row.get(0)?,
                    parent_id: row.get(1)?,
                    name: row.get(2)?,
                    icon: row.get(3)?,
                    color: row.get(4)?,
                    sort_order: row.get(5)?,
                    created_at: row.get(6)?,
                    updated_at: row.get(7)?,
                })
            })?
            .collect::<std::result::Result<Vec<_>, _>>()?;

        let mut counts: HashMap<String, u32> = HashMap::new();
        {
            let mut cstmt = self.conn.prepare(
                "SELECT ci.collection_id, COUNT(DISTINCT ci.item_id)
                 FROM collection_items ci
                 JOIN items i ON i.id = ci.item_id
                 WHERE i.deleted = 0
                 GROUP BY ci.collection_id",
            )?;
            let rows = cstmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, u32>(1)?)))?;
            for row in rows {
                let (cid, cnt) = row?;
                counts.insert(cid, cnt);
            }
        }

        let mut children_map: HashMap<Option<String>, Vec<Collection>> = HashMap::new();
        for c in cols {
            children_map.entry(c.parent_id.clone()).or_default().push(c);
        }

        fn build_nodes(
            parent: Option<String>,
            children_map: &HashMap<Option<String>, Vec<Collection>>,
            counts: &HashMap<String, u32>,
        ) -> Vec<CollectionTreeNode> {
            let Some(list) = children_map.get(&parent) else {
                return Vec::new();
            };
            list.iter()
                .map(|c| {
                    let children = build_nodes(Some(c.id.clone()), children_map, counts);
                    let direct = *counts.get(&c.id).unwrap_or(&0);
                    CollectionTreeNode {
                        collection: c.clone(),
                        item_count: direct,
                        children,
                    }
                })
                .collect()
        }

        Ok(build_nodes(None, &children_map, &counts))
    }

    /// Query literature items with Zotero-style hierarchical collection recursion,
    /// multi-tag intersection, reading status, starred, year range, and full-text search.
    pub fn query_item_ids(&self, filter: &FilterQuery) -> Result<Vec<String>> {
        let mut allowed_ids: Option<HashSet<String>> = None;

        // 1. Collection filter (optional recursive subcollections via recursive CTE)
        if let Some(ref col_id) = filter.collection_id {
            let mut set = HashSet::new();
            if filter.include_subcollections {
                let mut stmt = self.conn.prepare(
                    r#"
                    WITH RECURSIVE subcols(id) AS (
                        SELECT ?1
                        UNION ALL
                        SELECT c.id FROM collections c JOIN subcols s ON c.parent_id = s.id
                    )
                    SELECT DISTINCT ci.item_id
                    FROM collection_items ci
                    JOIN subcols s ON s.id = ci.collection_id
                    JOIN items i ON i.id = ci.item_id
                    WHERE i.deleted = 0
                    "#,
                )?;
                for row in stmt.query_map(params![col_id], |r| r.get::<_, String>(0))? {
                    set.insert(row?);
                }
            } else {
                let mut stmt = self.conn.prepare(
                    "SELECT DISTINCT ci.item_id FROM collection_items ci
                     JOIN items i ON i.id = ci.item_id
                     WHERE ci.collection_id = ?1 AND i.deleted = 0",
                )?;
                for row in stmt.query_map(params![col_id], |r| r.get::<_, String>(0))? {
                    set.insert(row?);
                }
            }
            intersect_set(&mut allowed_ids, set);
        }

        // 2. Unfiled items only
        if filter.unfiled_only == Some(true) {
            let mut stmt = self.conn.prepare(
                "SELECT i.id FROM items i
                 LEFT JOIN collection_items ci ON ci.item_id = i.id
                 WHERE i.deleted = 0 AND ci.collection_id IS NULL",
            )?;
            let mut set = HashSet::new();
            for row in stmt.query_map([], |r| r.get::<_, String>(0))? {
                set.insert(row?);
            }
            intersect_set(&mut allowed_ids, set);
        }

        // 3. Tag intersection (item must have all selected tags)
        for tag_id in &filter.tag_ids {
            let mut stmt = self.conn.prepare(
                "SELECT it.item_id FROM item_tags it
                 JOIN items i ON i.id = it.item_id
                 WHERE it.tag_id = ?1 AND i.deleted = 0",
            )?;
            let mut set = HashSet::new();
            for row in stmt.query_map(params![tag_id], |r| r.get::<_, String>(0))? {
                set.insert(row?);
            }
            intersect_set(&mut allowed_ids, set);
        }

        // 4. Full-text search across metadata, Markdown/Typst notes, and PDF text
        if let Some(ref raw_q) = filter.text {
            let q = raw_q.trim();
            if !q.is_empty() {
                let hits = self.search(q, 500)?;
                let set: HashSet<String> = hits.into_iter().map(|h| h.item_id).collect();
                intersect_set(&mut allowed_ids, set);
            }
        }

        // 5. Fetch base items matching scalar criteria
        // Standalone notes have a default value in reading_status, but no reading status in the UI.
        let mut stmt = self.conn.prepare(
            "SELECT id, reading_status, starred, year FROM items
             WHERE deleted = 0 AND (?1 OR item_type != 'note') ORDER BY updated_at DESC",
        )?;
        let rows = stmt.query_map([filter.statuses.is_empty()], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, i64>(2)? != 0,
                r.get::<_, Option<i32>>(3)?,
            ))
        })?;

        let status_set: HashSet<&str> = filter.statuses.iter().map(|s| s.as_str()).collect();
        let mut result = Vec::new();
        for row in rows {
            let (id, status, starred, year) = row?;
            if let Some(ref allowed) = allowed_ids {
                if !allowed.contains(&id) {
                    continue;
                }
            }
            if !status_set.is_empty() && !status_set.contains(status.as_str()) {
                continue;
            }
            if filter.starred_only == Some(true) && !starred {
                continue;
            }
            if let Some(yf) = filter.year_from {
                if year.map(|y| y < yf).unwrap_or(true) {
                    continue;
                }
            }
            if let Some(yt) = filter.year_to {
                if year.map(|y| y > yt).unwrap_or(true) {
                    continue;
                }
            }
            result.push(id);
        }
        Ok(result)
    }

    /// Unified full-text search across library metadata, Markdown/Typst notes, and PDF text.
    /// Automatically handles both >=3-char FTS5 trigram queries and 1–2-char CJK/Latin queries.
    pub fn search(&self, query: &str, limit: usize) -> Result<Vec<SearchHit>> {
        let q = query.trim();
        if q.is_empty() {
            return Ok(Vec::new());
        }

        let mut hits = Vec::new();
        let char_len = q.chars().count();

        if char_len >= 3 {
            let fts_q = format!("\"{}\"", q.replace('"', "\"\""));

            // Metadata hits
            let mut stmt = self.conn.prepare(
                "SELECT item_id, snippet(fts_library, 1, '[', ']', '...', 12), bm25(fts_library)
                 FROM fts_library WHERE fts_library MATCH ?1 ORDER BY bm25(fts_library) LIMIT ?2",
            )?;
            for row in stmt.query_map(params![&fts_q, limit as i64], |r| {
                Ok(SearchHit {
                    item_id: r.get(0)?,
                    source: "library".into(),
                    block_id: None,
                    page_index: None,
                    snippet: r.get(1)?,
                    score: -r.get::<_, f64>(2)?,
                })
            })? {
                hits.push(row?);
            }

            // Note block hits (Markdown & Typst source!)
            let mut nstmt = self.conn.prepare(
                "SELECT item_id, block_id, page_index, snippet(fts_notes, 3, '[', ']', '...', 12), bm25(fts_notes)
                 FROM fts_notes WHERE fts_notes MATCH ?1
                 AND item_id IN (SELECT id FROM items WHERE deleted = 0)
                 ORDER BY bm25(fts_notes) LIMIT ?2",
            )?;
            for row in nstmt.query_map(params![&fts_q, limit as i64], |r| {
                Ok(SearchHit {
                    item_id: r.get(0)?,
                    source: "note".into(),
                    block_id: Some(r.get(1)?),
                    page_index: Some(r.get::<_, i64>(2)? as u32),
                    snippet: r.get(3)?,
                    score: -r.get::<_, f64>(4)?,
                })
            })? {
                hits.push(row?);
            }

            // PDF page text hits
            let mut pstmt = self.conn.prepare(
                "SELECT item_id, page_index, snippet(fts_pdf_text, 2, '[', ']', '...', 12), bm25(fts_pdf_text)
                 FROM fts_pdf_text WHERE fts_pdf_text MATCH ?1
                 AND item_id IN (SELECT id FROM items WHERE deleted = 0)
                 ORDER BY bm25(fts_pdf_text)",
            )?;
            let mut rows = pstmt.query(params![&fts_q])?;
            let mut remaining = limit;
            while remaining > 0 {
                let Some(r) = rows.next()? else { break };
                let item_id = r.get::<_, String>(0)?;
                let source = r.get::<_, u32>(1)?;
                let indices = match self.pdf_positions.get(&item_id) {
                    Some(map) => match map.get(&source) {
                        Some(indices) => indices.as_slice(),
                        None => continue, // Deleted pages must not consume the search limit.
                    },
                    None => std::slice::from_ref(&source),
                };
                for &page_index in indices.iter().take(remaining) {
                    hits.push(SearchHit {
                        item_id: item_id.clone(),
                        source: "pdf".into(),
                        block_id: None,
                        page_index: Some(page_index),
                        snippet: r.get(2)?,
                        score: -r.get::<_, f64>(3)?,
                    });
                    remaining -= 1;
                }
            }
        } else {
            // Short 1–2 char fallback (e.g. "RL", "公式", "扩散")
            let pat = format!("%{q}%");
            let mut stmt = self.conn.prepare(
                "SELECT id, title FROM items
                 WHERE deleted = 0 AND (title LIKE ?1 OR authors_text LIKE ?1 OR venue LIKE ?1 OR abstract_text LIKE ?1 OR citekey LIKE ?1)
                 LIMIT ?2",
            )?;
            for row in stmt.query_map(params![&pat, limit as i64], |r| {
                Ok(SearchHit {
                    item_id: r.get(0)?,
                    source: "library".into(),
                    block_id: None,
                    page_index: None,
                    snippet: r.get(1)?,
                    score: 1.0,
                })
            })? {
                hits.push(row?);
            }

            let mut nstmt = self.conn.prepare(
                "SELECT item_id, block_id, page_index, substr(content, 1, 120) FROM notes_index
                 WHERE content LIKE ?1 AND item_id IN (SELECT id FROM items WHERE deleted = 0)
                 LIMIT ?2",
            )?;
            for row in nstmt.query_map(params![&pat, limit as i64], |r| {
                Ok(SearchHit {
                    item_id: r.get(0)?,
                    source: "note".into(),
                    block_id: Some(r.get(1)?),
                    page_index: Some(r.get::<_, i64>(2)? as u32),
                    snippet: r.get(3)?,
                    score: 0.9,
                })
            })? {
                hits.push(row?);
            }
        }

        hits.sort_by(|a, b| b.score.total_cmp(&a.score));
        hits.truncate(limit);
        Ok(hits)
    }

    // ---- Local-Only Sync Watermark & Remote Cache Tables ----

    pub fn get_sync_doc_state(&self, doc_key: &str) -> Result<(Vec<u8>, u64)> {
        let mut stmt = self
            .conn
            .prepare("SELECT pushed_vv, next_seq FROM sync_doc_state WHERE doc_key = ?1")?;
        let mut rows = stmt.query([doc_key])?;
        if let Some(r) = rows.next()? {
            let vv: Vec<u8> = r.get(0)?;
            let next_seq: i64 = r.get(1)?;
            Ok((vv, next_seq.max(1) as u64))
        } else {
            Ok((Vec::new(), 1))
        }
    }

    pub fn set_sync_doc_state(
        &self,
        doc_key: &str,
        pushed_vv: &[u8],
        next_seq: u64,
        now_ms: i64,
    ) -> Result<()> {
        self.conn.execute(
            "INSERT INTO sync_doc_state (doc_key, pushed_vv, next_seq, updated_at)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(doc_key) DO UPDATE SET
               pushed_vv = excluded.pushed_vv,
               next_seq = excluded.next_seq,
               updated_at = excluded.updated_at",
            params![doc_key, pushed_vv, next_seq as i64, now_ms],
        )?;
        Ok(())
    }

    pub fn has_seen_remote_file(&self, rel_path: &str) -> Result<bool> {
        let mut stmt = self
            .conn
            .prepare("SELECT 1 FROM sync_seen_files WHERE rel_path = ?1 LIMIT 1")?;
        Ok(stmt.query([rel_path])?.next()?.is_some())
    }

    pub fn mark_seen_remote_file(&self, rel_path: &str, now_ms: i64) -> Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO sync_seen_files (rel_path, applied_at) VALUES (?1, ?2)",
            params![rel_path, now_ms],
        )?;
        Ok(())
    }

    pub fn unmark_seen_remote_file(&self, rel_path: &str) -> Result<()> {
        self.conn.execute(
            "DELETE FROM sync_seen_files WHERE rel_path = ?1",
            params![rel_path],
        )?;
        Ok(())
    }

    pub fn get_sync_kv(&self, key: &str) -> Result<Option<String>> {
        let mut stmt = self
            .conn
            .prepare("SELECT value FROM sync_kv WHERE key = ?1")?;
        let mut rows = stmt.query([key])?;
        if let Some(r) = rows.next()? {
            Ok(Some(r.get(0)?))
        } else {
            Ok(None)
        }
    }

    pub fn set_sync_kv(&self, key: &str, value: &str) -> Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO sync_kv (key, value) VALUES (?1, ?2)",
            params![key, value],
        )?;
        Ok(())
    }

    pub fn delete_sync_kv(&self, key: &str) -> Result<()> {
        self.conn
            .execute("DELETE FROM sync_kv WHERE key = ?1", params![key])?;
        Ok(())
    }

    pub fn get_drive_folder_id(&self, rel_dir: &str) -> Result<Option<String>> {
        let mut stmt = self
            .conn
            .prepare("SELECT folder_id FROM sync_drive_folders WHERE rel_dir = ?1")?;
        let mut rows = stmt.query([rel_dir])?;
        if let Some(r) = rows.next()? {
            Ok(Some(r.get(0)?))
        } else {
            Ok(None)
        }
    }

    pub fn set_drive_folder_id(&self, rel_dir: &str, folder_id: &str) -> Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO sync_drive_folders (rel_dir, folder_id) VALUES (?1, ?2)",
            params![rel_dir, folder_id],
        )?;
        Ok(())
    }

    pub fn remove_drive_folder_id(&self, rel_dir: &str) -> Result<()> {
        self.conn.execute(
            "DELETE FROM sync_drive_folders WHERE rel_dir = ?1",
            params![rel_dir],
        )?;
        Ok(())
    }

    pub fn reset_sync_state(&self) -> Result<()> {
        self.conn.execute_batch(
            "DELETE FROM sync_doc_state;
             DELETE FROM sync_seen_files;
             DELETE FROM sync_drive_folders;
             DELETE FROM sync_kv WHERE key IN ('drive_start_page_token', 'attachment_inventory',
               'attachment_cleanup', 'mirror_exported', 'last_sync_report_json', 'last_sync_at_ms');",
        )?;
        Ok(())
    }
}

fn intersect_set(target: &mut Option<HashSet<String>>, next: HashSet<String>) {
    match target {
        Some(existing) => {
            existing.retain(|id| next.contains(id));
        }
        None => {
            *target = Some(next);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn migrate_existing_notes_without_resetting_sync_progress() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("local_index.db");
        let old = Connection::open(&path)?;
        old.execute_batch(
            "CREATE TABLE notes_index (
                block_id TEXT PRIMARY KEY, item_id TEXT NOT NULL, page_index INTEGER NOT NULL,
                format TEXT NOT NULL, content TEXT NOT NULL, updated_at INTEGER NOT NULL DEFAULT 0
             );
             CREATE INDEX idx_notes_item ON notes_index(item_id);
             INSERT INTO notes_index VALUES ('shared', 'first', 3, 'typst', 'original', 12);
             CREATE TABLE sync_seen_files (rel_path TEXT PRIMARY KEY, applied_at INTEGER NOT NULL);
             INSERT INTO sync_seen_files VALUES ('sync/catalog/ops_1.loro', 42);",
        )?;
        drop(old);

        let db = IndexDb::open(&path)?;
        db.conn.execute(
            "INSERT INTO notes_index (item_id, block_id, page_index, format, content)
             VALUES ('second', 'shared', 0, 'markdown', 'another')",
            [],
        )?;
        drop(db);

        let db = IndexDb::open(&path)?;
        assert!(db.has_seen_remote_file("sync/catalog/ops_1.loro")?);
        let count: i64 = db.conn.query_row(
            "SELECT count(*) FROM notes_index WHERE block_id = 'shared'
             AND ((item_id = 'first' AND page_index = 3 AND format = 'typst'
                   AND content = 'original' AND updated_at = 12)
               OR (item_id = 'second' AND content = 'another'))",
            [],
            |row| row.get(0),
        )?;
        assert_eq!(count, 2);
        Ok(())
    }
}
