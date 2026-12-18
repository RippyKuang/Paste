use crate::catalog::{val_i64, val_str};
use anyhow::{Result, ensure};
use loro::{LoroDoc, LoroValue};
use paste_model::{CanvasPage, PageAction, PageBatch, PageBatchAction, PdfSource, new_id};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

/// An append-only Loro list orders concurrent edits. Keep removed sheets as
/// anchors during replay: another device can still have inserted next to one.
#[derive(Serialize, Deserialize)]
struct Edit {
    source_count: u32,
    #[serde(flatten)]
    change: Change,
}

// Preserve the original wire format for single-page edits.
#[derive(Serialize, Deserialize)]
#[serde(untagged)]
enum Change {
    Single {
        target: String,
        action: PageAction,
        id: String,
    },
    Batch {
        batch: PageBatch,
        copies: Vec<CanvasPage>,
    },
    Import {
        after: String,
        files: Vec<(String, u32)>,
        id: String,
    },
}

/// Cached projection. Untouched documents use their original indices directly.
#[derive(Default)]
pub(crate) struct PageOrder {
    pub pages: Vec<CanvasPage>,
    pub pdf_sources: Vec<PdfSource>,
    hidden: HashSet<String>,
    positions: HashMap<String, u32>,
    source_count: u32,
}

impl PageOrder {
    pub fn load(doc: &LoroDoc) -> Self {
        let LoroValue::List(entries) = doc.get_list("page_edits").get_deep_value() else {
            return Self::default();
        };
        let mut pages = Vec::<CanvasPage>::new();
        let mut hidden = HashSet::new();
        let mut source_count = match doc.get_map("page_settings").get_deep_value() {
            LoroValue::Map(map) => val_i64(map.get("sourceCount")).unwrap_or(0).max(0) as u32,
            _ => 0,
        };
        let edits: Vec<_> = entries
            .iter()
            .filter_map(|value| serde_json::from_str::<Edit>(&val_str(Some(value))?).ok())
            .collect();
        // Reserve even the original pages that became blank after an
        // attachment replacement. Two devices may have imported independently.
        let mut offset = edits
            .iter()
            .map(|e| e.source_count)
            .max()
            .unwrap_or(0)
            .max(source_count);
        let mut pdf_sources = Vec::new();
        let mut sources = 0;
        for edit in edits {
            if source_count == 0 {
                source_count = edit.source_count;
            }
            // A later attachment can add PDF pages to a one-sheet placeholder.
            // If a replacement PDF is shorter, retain old ink on blank sheets.
            let count = sources.max(source_count).max(edit.source_count);
            pages.extend((sources..count).map(|i| CanvasPage {
                id: format!("source:{i}"),
                source_index: i,
                is_blank: i >= source_count,
            }));
            sources = count;
            let (target, action, id) = match edit.change {
                Change::Single { target, action, id } => (target, action, id),
                Change::Batch { batch, copies } => {
                    Self::apply_batch(&mut pages, &mut hidden, batch, copies);
                    continue;
                }
                Change::Import { after, files, id } => {
                    let at = pages
                        .iter()
                        .position(|p| p.id == after)
                        .map_or(pages.len(), |i| i + 1);
                    let mut added = Vec::new();
                    for (sha256, count) in files {
                        if !valid_file(&sha256, count) || offset.checked_add(count).is_none() {
                            continue;
                        }
                        pdf_sources.push(PdfSource {
                            sha256,
                            start: offset,
                            count,
                        });
                        for source_index in offset..offset + count {
                            added.push(CanvasPage {
                                id: format!("{id}:{}", added.len()),
                                source_index,
                                is_blank: false,
                            });
                        }
                        offset += count;
                    }
                    pages.splice(at..at, added);
                    continue;
                }
            };
            let Some(index) = pages.iter().position(|p| p.id == target) else {
                continue;
            };
            match action {
                PageAction::Delete => {
                    // Two peers can each delete the other's last remaining sheet.
                    if pages.len() > hidden.len() + 1 {
                        hidden.insert(target);
                    }
                }
                PageAction::InsertBefore | PageAction::InsertAfter => {
                    let at = index + usize::from(action == PageAction::InsertAfter);
                    let source_index = pages[index].source_index;
                    pages.insert(
                        at,
                        CanvasPage {
                            id,
                            source_index,
                            is_blank: true,
                        },
                    );
                }
            }
        }
        pages.retain(|page| !hidden.contains(&page.id));
        let positions = pages
            .iter()
            .enumerate()
            .map(|(i, page)| (page.id.clone(), i as u32))
            .collect();
        Self {
            pages,
            pdf_sources,
            hidden,
            positions,
            source_count,
        }
    }

    pub fn insert_pdfs(
        &mut self,
        doc: &LoroDoc,
        source_count: u32,
        after: &str,
        files: Vec<(String, u32)>,
    ) -> Result<()> {
        ensure!(
            source_count > 0
                && !files.is_empty()
                && files.iter().all(|(sha, count)| valid_file(sha, *count)),
            "invalid PDF pages"
        );
        if self.pages.is_empty() {
            ensure!(
                after
                    .strip_prefix("source:")
                    .and_then(|i| i.parse::<u32>().ok())
                    .is_some_and(|i| i < source_count && after == format!("source:{i}")),
                "unknown page"
            );
        } else {
            ensure!(
                self.source_count == source_count && self.positions.contains_key(after),
                "page no longer exists"
            );
        }
        self.append(
            doc,
            Edit {
                source_count,
                change: Change::Import {
                    after: after.into(),
                    files,
                    id: new_id(),
                },
            },
        )
    }

    fn append(&mut self, doc: &LoroDoc, edit: Edit) -> Result<()> {
        doc.get_list("page_edits")
            .push(serde_json::to_string(&edit)?)?;
        doc.commit();
        *self = Self::load(doc);
        Ok(())
    }

    pub fn edit(
        &mut self,
        doc: &LoroDoc,
        source_count: u32,
        target: &str,
        action: PageAction,
    ) -> Result<()> {
        ensure!(source_count > 0, "missing source pages");
        let count = if self.pages.is_empty() {
            let index = target
                .strip_prefix("source:")
                .and_then(|s| s.parse::<u32>().ok());
            ensure!(
                index.is_some_and(|i| i < source_count && target == format!("source:{i}")),
                "unknown page"
            );
            source_count as usize
        } else {
            ensure!(
                self.source_count == source_count,
                "source page count changed"
            );
            ensure!(self.positions.contains_key(target), "page already deleted");
            self.pages.len()
        };
        ensure!(
            action != PageAction::Delete || count > 1,
            "cannot delete the only page"
        );
        let edit = Edit {
            source_count,
            change: Change::Single {
                target: target.into(),
                action,
                id: new_id(),
            },
        };
        self.append(doc, edit)
    }

    fn apply_batch(
        pages: &mut Vec<CanvasPage>,
        hidden: &mut HashSet<String>,
        batch: PageBatch,
        mut copies: Vec<CanvasPage>,
    ) {
        let ids: HashSet<_> = batch.page_ids.iter().collect();
        if batch.action == PageBatchAction::Restore {
            hidden.retain(|id| !ids.contains(id));
            return;
        }
        if batch.action == PageBatchAction::Delete {
            for p in pages.iter() {
                if pages.len() <= hidden.len() + 1 {
                    break;
                }
                if ids.contains(&p.id) {
                    hidden.insert(p.id.clone());
                }
            }
            return;
        }
        let mut at = batch
            .before
            .as_ref()
            .and_then(|id| pages.iter().position(|p| p.id == *id))
            .unwrap_or(pages.len());
        if batch.action == PageBatchAction::Move {
            // Calculate the gap in the remaining pages before removing any.
            at = pages[..at].iter().filter(|p| !ids.contains(&p.id)).count();
            let mut moved = HashMap::new();
            pages.retain(|p| {
                if !ids.contains(&p.id) {
                    return true;
                }
                moved.insert(p.id.clone(), p.clone());
                false
            });
            pages.splice(
                at..at,
                batch.page_ids.iter().filter_map(|id| moved.remove(id)),
            );
        } else {
            // Imports can interleave on sync, changing the virtual indices.
            // Resolve each copy through the stable ID of its source sheet.
            let originals: HashMap<_, _> = pages
                .iter()
                .filter(|p| ids.contains(&p.id))
                .map(|p| (&p.id, p))
                .collect();
            for (p, id) in copies.iter_mut().zip(&batch.page_ids) {
                if let Some(original) = originals.get(id) {
                    p.source_index = original.source_index;
                    p.is_blank = original.is_blank;
                }
            }
            pages.splice(at..at, copies);
        }
    }

    /// Commit the entire operation as one log entry. Return old -> new
    /// annotation indices for independent copies, including duplicate PDFs.
    pub fn edit_batch(
        &mut self,
        doc: &LoroDoc,
        source_count: u32,
        mut batch: PageBatch,
    ) -> Result<HashMap<u32, u32>> {
        ensure!(
            source_count > 0 && (self.pages.is_empty() || self.source_count == source_count),
            "source page count changed"
        );
        if batch.action == PageBatchAction::Restore {
            ensure!(
                !batch.page_ids.is_empty()
                    && batch.page_ids.iter().all(|id| self.hidden.contains(id)),
                "page no longer deleted"
            );
            self.append(
                doc,
                Edit {
                    source_count,
                    change: Change::Batch {
                        batch,
                        copies: vec![],
                    },
                },
            )?;
            return Ok(HashMap::new());
        }
        let resolve = |id: &String| {
            if !self.pages.is_empty() {
                return self.positions.get(id).copied();
            }
            let index = id.strip_prefix("source:")?.parse::<u32>().ok()?;
            (index < source_count && *id == format!("source:{index}")).then_some(index)
        };
        let mut indices: Vec<_> = batch
            .page_ids
            .iter()
            .map(resolve)
            .collect::<Option<_>>()
            .ok_or_else(|| anyhow::anyhow!("selected page no longer exists"))?;
        indices.sort_unstable();
        indices.dedup();
        ensure!(!indices.is_empty(), "no pages selected");
        let count = if self.pages.is_empty() {
            source_count as usize
        } else {
            self.pages.len()
        };
        ensure!(
            batch.action != PageBatchAction::Delete || indices.len() < count,
            "cannot delete all pages"
        );
        ensure!(
            batch.before.as_ref().is_none_or(|id| resolve(id).is_some()),
            "paste destination no longer exists"
        );
        batch.page_ids = indices
            .iter()
            .map(|&i| self.id_at(i))
            .collect::<Result<_>>()?;
        let mut copies = Vec::new();
        if batch.action == PageBatchAction::Copy {
            for &index in &indices {
                let src = self.pages.get(index as usize);
                copies.push(CanvasPage {
                    id: new_id(),
                    source_index: src.map_or(index, |p| p.source_index),
                    is_blank: src.is_some_and(|p| p.is_blank),
                });
            }
        }
        let copy_ids: Vec<_> = copies.iter().map(|p| p.id.clone()).collect();
        let edit = Edit {
            source_count,
            change: Change::Batch { batch, copies },
        };
        self.append(doc, edit)?;
        Ok(indices
            .into_iter()
            .zip(copy_ids)
            .map(|(i, id)| (i, self.positions[&id]))
            .collect())
    }

    pub fn id_at(&self, index: u32) -> Result<String> {
        if self.pages.is_empty() {
            return Ok(format!("source:{index}"));
        }
        let page = self
            .pages
            .get(index as usize)
            .ok_or_else(|| anyhow::anyhow!("unknown page"))?;
        Ok(page.id.clone())
    }

    pub fn position(&self, id: Option<String>, original: u32) -> Option<u32> {
        if self.pages.is_empty() {
            return Some(original);
        }
        // Existing annotations created before page editing have no pageId.
        let key = id.unwrap_or_else(|| format!("source:{original}"));
        self.positions.get(&key).copied()
    }
}

fn valid_file(sha: &str, count: u32) -> bool {
    sha.len() == 64
        && sha.bytes().all(|b| b.is_ascii_hexdigit())
        && (1..=1_000_000).contains(&count)
}
