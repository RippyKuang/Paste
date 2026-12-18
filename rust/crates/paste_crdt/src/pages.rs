use crate::catalog::{val_i64, val_str};
use anyhow::{Result, ensure};
use loro::{LoroDoc, LoroValue};
use paste_model::{CanvasPage, PageAction, new_id};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

/// An append-only Loro list orders concurrent edits. Keep removed sheets as
/// anchors during replay: another device can still have inserted next to one.
#[derive(Serialize, Deserialize)]
struct Edit {
    target: String,
    action: PageAction,
    id: String,
    source_count: u32,
}

/// Cached projection. Untouched documents use their original indices directly.
#[derive(Default)]
pub(crate) struct PageOrder {
    pub pages: Vec<CanvasPage>,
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
        let mut sources = 0;
        for value in entries.iter() {
            let Some(edit) =
                val_str(Some(value)).and_then(|s| serde_json::from_str::<Edit>(&s).ok())
            else {
                continue;
            };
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
            let Some(index) = pages.iter().position(|p| p.id == edit.target) else {
                continue;
            };
            match edit.action {
                PageAction::Delete => {
                    // Two peers can each delete the other's last remaining sheet.
                    if pages.len() > hidden.len() + 1 {
                        hidden.insert(edit.target);
                    }
                }
                PageAction::InsertBefore | PageAction::InsertAfter => {
                    let at = index + usize::from(edit.action == PageAction::InsertAfter);
                    let source_index = pages[index].source_index;
                    pages.insert(
                        at,
                        CanvasPage {
                            id: edit.id,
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
            positions,
            source_count,
        }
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
            target: target.into(),
            action,
            id: new_id(),
            source_count,
        };
        doc.get_list("page_edits")
            .push(serde_json::to_string(&edit)?)?;
        doc.commit();
        *self = Self::load(doc);
        Ok(())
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
