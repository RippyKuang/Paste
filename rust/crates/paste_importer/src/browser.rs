//! A browser capture is metadata and optional already-downloaded bytes. No
//! site-provided URL or filename is ever opened by the engine.
use crate::inspect_pdf_bytes;
use anyhow::{Result, ensure};
use paste_model::{Author, Collection, Item, ItemType, new_id};
use paste_store::{BlobStore, PasteVault};
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::sync::LazyLock;

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Capture {
    title: String,
    url: String,
    authors: Vec<String>,
    year: Option<i32>,
    venue: String,
    doi: String,
    arxiv_id: String,
    abstract_text: String,
    keywords: Vec<String>,
    direct_pdf: bool,
    lookup: bool,
    academic: bool,
    classify: bool,
}

#[derive(Serialize, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Saved {
    pub item_id: String,
    pub title: String,
    pub duplicate: bool,
    pub has_pdf: bool,
    pub attached: bool,
    pub collection_ids: Vec<String>,
    pub reason: &'static str,
}

fn clean(value: &str, limit: usize) -> String {
    value
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .take(limit)
        .collect()
}

fn author(raw: &str) -> Author {
    let name = clean(raw, 150);
    let (family, given) = if let Some((family, given)) = name.split_once(',') {
        (family, given)
    } else if let Some((given, family)) = name.rsplit_once(' ') {
        (family, given)
    } else {
        (name.as_str(), "")
    };
    Author {
        given: given.trim().into(),
        family: family.trim().into(),
    }
}

fn doi(value: &str) -> Option<String> {
    static RE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)10\.\d{4,9}/[^\s?#]+").unwrap());
    RE.find(value).map(|m| {
        m.as_str()
            .trim_end_matches(['.', ',', ';'])
            .to_ascii_lowercase()
    })
}

fn arxiv(value: &str) -> Option<String> {
    let id = crate::online::arxiv_id(value)?;
    Some(
        id.rsplit_once('v')
            .filter(|(_, v)| v.chars().all(|c| c.is_ascii_digit()))
            .map_or(&*id, |(base, _)| base)
            .to_owned(),
    )
}

fn compact(text: &str) -> String {
    text.chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}

fn duplicate<'a>(items: &'a [Item], incoming: &Item, sha: Option<&str>) -> Option<&'a Item> {
    let title = compact(&incoming.title);
    items
        .iter()
        .filter(|i| i.item_type != ItemType::Note)
        .filter_map(|i| {
            let same_doi = i.doi.as_deref().and_then(doi);
            let same_arxiv = i
                .arxiv_id
                .as_deref()
                .and_then(arxiv)
                .or_else(|| i.doi.as_deref().and_then(arxiv));
            let score = if sha.is_some() && i.pdf_sha256.as_deref() == sha {
                5
            } else if incoming.doi.is_some() && same_doi == incoming.doi {
                4
            } else if incoming.arxiv_id.is_some() && same_arxiv == incoming.arxiv_id {
                3
            } else if (incoming.doi.is_some() && same_doi.is_some())
                || (incoming.arxiv_id.is_some() && same_arxiv.is_some())
            {
                return None;
            } else if i.url == incoming.url {
                2
            } else if incoming.item_type != ItemType::Misc
                && i.item_type != ItemType::Misc
                && (sha.is_none() || i.pdf_sha256.is_none())
                && title.chars().count() >= 12
                && compact(&i.title) == title
                && (i.year.is_none() || incoming.year.is_none() || i.year == incoming.year)
            {
                1
            } else {
                return None;
            };
            Some(((score, !i.deleted), i))
        })
        .max_by_key(|(score, _)| *score)
        .map(|(_, item)| item)
}

// Bilingual aliases cover common cold starts; custom collections are also
// learned directly from their names and the papers already filed in them.
const TOPICS: &[&[&str]] = &[
    &[
        "人形机器人",
        "人形",
        "humanoid",
        "humanoids",
        "humanoid robots",
        "humanoid robotics",
        "双足机器人",
        "bipedal locomotion",
    ],
    &["视觉语言动作模型", "vla", "vision language action"],
    &[
        "视觉语言模型",
        "vlm",
        "vlms",
        "vision language models",
        "vision language model",
        "视觉语言",
    ],
    &["强化学习", "rl", "reinforcement learning"],
    &[
        "大语言模型",
        "llm",
        "llms",
        "large language model",
        "large language models",
        "大模型",
    ],
    &[
        "路径规划",
        "path planning",
        "motion planning",
        "运动规划",
        "trajectory planning",
        "trajectory replanning",
        "轨迹重规划",
        "轨迹规划",
    ],
    &[
        "SLAM",
        "slam",
        "simultaneous localization and mapping",
        "同步定位与建图",
    ],
    &["自动驾驶", "autonomous driving", "self driving"],
    &[
        "计算机视觉",
        "computer vision",
        "object detection",
        "image segmentation",
        "目标检测",
    ],
    &[
        "自然语言处理",
        "nlp",
        "natural language processing",
        "machine translation",
        "机器翻译",
    ],
    &[
        "机器人",
        "robotics",
        "robot manipulation",
        "robot learning",
        "robotic manipulation",
    ],
    &[
        "机器学习",
        "machine learning",
        "deep learning",
        "深度学习",
        "neural networks",
        "神经网络",
    ],
    &["生物医学", "biomedical", "clinical trial", "临床试验"],
    &["材料科学", "materials science", "nanomaterials", "纳米材料"],
];

fn words(raw: &str) -> String {
    raw.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

fn contains(haystack: &str, needle: &str) -> bool {
    if needle.chars().count() < 2 {
        return false;
    }
    if needle.is_ascii() {
        haystack.contains(&format!(" {needle} "))
    } else {
        haystack.contains(needle)
    }
}

fn terms(raw: &str) -> HashSet<String> {
    let mut set = HashSet::new();
    for word in words(raw).split_whitespace() {
        if word.is_ascii() {
            if word.len() >= 3
                && !matches!(
                    word,
                    "the"
                        | "for"
                        | "and"
                        | "from"
                        | "with"
                        | "based"
                        | "using"
                        | "via"
                        | "learning"
                        | "paper"
                        | "study"
                        | "towards"
                        | "model"
                        | "models"
                        | "new"
                        | "method"
                        | "approach"
                        | "toward"
                        | "analysis"
                        | "that"
                        | "this"
                        | "are"
                        | "our"
                )
            {
                set.insert(word.into());
            }
        } else {
            let chars: Vec<_> = word.chars().collect();
            for pair in chars.windows(2) {
                set.insert(pair.iter().collect());
            }
        }
    }
    set
}

#[derive(Debug)]
enum Suggestion<'a> {
    Existing(&'a str, &'static str),
    Topic(&'static str),
    None,
}

fn recommend<'a>(
    item: &Item,
    keywords: &[String],
    cols: &'a [Collection],
    items: &'a [Item],
) -> Suggestion<'a> {
    let main = format!(
        " {} ",
        words(&format!("{} {}", item.title, keywords.join(" ")))
    );
    let abstract_text = format!(" {} ", words(&item.abstract_text));
    let mut topics: Vec<_> = TOPICS
        .iter()
        .filter(|aliases| {
            aliases
                .iter()
                .any(|alias| contains(&main, &alias.to_lowercase()))
        })
        .collect();
    if topics.iter().any(|a| a[0] == "人形机器人") {
        topics.retain(|a| a[0] != "机器人");
    }
    let mut scores = HashMap::new();
    for col in cols {
        let name = words(&col.name);
        let aliases = TOPICS
            .iter()
            .find(|group| group.iter().any(|alias| alias.eq_ignore_ascii_case(&name)));
        let matches = |text: &str| {
            contains(text, &name)
                || aliases.is_some_and(|group| {
                    group
                        .iter()
                        .any(|alias| contains(text, &alias.to_lowercase()))
                })
        };
        let score = if matches(&main) {
            8.0
        } else if matches(&abstract_text) {
            3.0
        } else {
            0.0
        };
        scores.insert(col.id.as_str(), (score, 0.0_f64));
    }

    // Binary term cosine on titles and keywords. Only two or more shared
    // terms can nominate a collection. A large folder gets no size bonus.
    let query = terms(&main);
    if query.len() >= 2 {
        for known in items
            .iter()
            .filter(|p| !p.deleted && p.item_type != ItemType::Note && !p.collection_ids.is_empty())
        {
            let terms = terms(&known.title);
            let common = query.intersection(&terms).count();
            if common < 2 {
                continue;
            }
            let similarity = common as f64 / ((query.len() * terms.len()) as f64).sqrt();
            for id in &known.collection_ids {
                if let Some((_, best)) = scores.get_mut(id.as_str()) {
                    *best = best.max(similarity);
                }
            }
        }
    }
    let mut ranked: Vec<_> = scores
        .into_iter()
        .map(|(id, (name, similar))| (id, name + similar * 6.0, name > 0.0))
        .collect();
    ranked.sort_by(|a, b| b.1.total_cmp(&a.1));
    if let Some(&(id, score, named)) = ranked.first()
        && score >= 2.6
        && ranked.get(1).is_none_or(|other| score - other.1 > 0.45)
    {
        return Suggestion::Existing(id, if named { "topic" } else { "similar" });
    }
    // Bootstrap an empty library without creating folders in a curated tree.
    if topics.len() == 1
        && ranked.first().is_none_or(|(_, score, _)| *score < 2.6)
        && (cols.is_empty()
            || cols
                .iter()
                .any(|c| c.parent_id.is_none() && c.name == "网页导入"))
    {
        return Suggestion::Topic(topics[0][0]);
    }
    Suggestion::None
}

pub fn save_capture(vault: &PasteVault, page: Capture, pdf_path: Option<&Path>) -> Result<Saved> {
    let source = reqwest::Url::parse(&page.url)?;
    ensure!(
        matches!(source.scheme(), "http" | "https")
            && source.host_str().is_some()
            && source.username().is_empty()
            && source.password().is_none(),
        "invalid source"
    );
    let mut incoming = Item::new(new_id(), clean(&page.title, 1500));
    ensure!(!incoming.title.is_empty(), "empty title");
    incoming.url = Some(page.url);
    incoming.authors = page
        .authors
        .iter()
        .filter(|s| !s.trim().is_empty())
        .take(300)
        .map(|s| author(s))
        .collect();
    incoming.year = page.year.filter(|y| (1000..=2200).contains(y));
    incoming.venue = clean(&page.venue, 300);
    incoming.abstract_text = clean(&page.abstract_text, 20000);
    incoming.doi = doi(&page.doi);
    incoming.arxiv_id = arxiv(&page.arxiv_id)
        .or_else(|| arxiv(source.as_str()))
        .or_else(|| arxiv(&page.doi));

    let bytes = pdf_path.map(std::fs::read).transpose()?;
    let inspected = bytes
        .as_deref()
        .filter(|b| b.starts_with(b"%PDF-"))
        .and_then(|b| inspect_pdf_bytes(b).ok())
        .filter(|p| !p.pages.is_empty());
    let mut sha = None;
    if let Some((pdf, data)) = inspected.as_ref().zip(bytes.as_deref()) {
        if page.direct_pdf
            && let Some(title) = &pdf.title
        {
            incoming.title = clean(title, 1500);
        }
        if incoming.authors.is_empty() {
            incoming.authors.clone_from(&pdf.authors);
        }
        incoming.year = incoming.year.or(pdf.year);
        if page.direct_pdf && incoming.doi.is_none() && incoming.arxiv_id.is_none() {
            incoming.doi = pdf.detected_doi.as_deref().and_then(doi);
            incoming.arxiv_id = pdf.detected_arxiv_id.as_deref().and_then(arxiv);
        }
        sha = Some(BlobStore::sha256_hex(data));
    }
    // An online PDF tab often supplies only an identifier as its title.
    // Resolve it while the browser downloads the file, outside the catalog lock.
    if page.lookup && (incoming.authors.is_empty() || arxiv(&incoming.title).is_some()) {
        let meta = crate::lookup(&incoming);
        match meta {
            Ok(meta) => {
                meta.apply_to(&mut incoming);
                incoming.arxiv_id = incoming.arxiv_id.as_deref().and_then(arxiv);
                incoming.url = Some(source.to_string());
            }
            // A failed preview must not leave a placeholder before the file
            // arrives. A completed download can still be saved offline.
            Err(error) if pdf_path.is_none() => return Err(error),
            Err(_) => {}
        }
    }
    if incoming.arxiv_id.is_some() {
        incoming.item_type = ItemType::Preprint;
    } else if !page.academic && incoming.doi.is_none() && !page.direct_pdf && sha.is_none() {
        incoming.item_type = ItemType::Misc;
    }

    // Keep lookup and insert in one catalog transaction, including simultaneous
    // clicks in two browsers. Never restore trashed papers or replace a PDF.
    let saved = vault.with_catalog_batch(|catalog| {
        let items = catalog.list_items()?;
        let previous = duplicate(&items, &incoming, sha.as_deref());
        let mut reason = "unfiled";
        let mut item = if let Some(existing) = previous {
            ensure!(!existing.deleted, "item_in_trash");
            reason = "existing";
            let mut merged = existing.clone();
            if (arxiv(&merged.title).is_some()
                || merged.title == "未命名文献"
                || merged.title == merged.url.as_deref().unwrap_or_default()
                || (merged.title.to_ascii_lowercase().ends_with(".pdf")
                    && merged.authors.is_empty()))
                && arxiv(&incoming.title).is_none()
                && !incoming.authors.is_empty()
            {
                merged.title = incoming.title;
            }
            if merged.url.is_none() {
                merged.url = incoming.url;
            }
            if merged.doi.is_none() {
                merged.doi = incoming.doi;
            }
            if merged.arxiv_id.is_none() {
                merged.arxiv_id = incoming.arxiv_id;
            }
            if merged.authors.is_empty() {
                merged.authors = incoming.authors;
            }
            if merged.venue.is_empty() {
                merged.venue = incoming.venue;
            }
            if merged.abstract_text.is_empty() {
                merged.abstract_text = incoming.abstract_text;
            }
            if merged.year.is_none() {
                merged.year = incoming.year;
            }
            if merged.citekey == existing.generate_citekey() {
                merged.citekey = merged.generate_citekey();
            }
            merged
        } else {
            incoming.citekey = incoming.generate_citekey();
            incoming
        };
        let mut attached = false;
        if let (Some(pdf), Some(data), Some(hash)) = (&inspected, &bytes, sha.as_deref())
            && (item.pdf_sha256.is_none()
                || (item.pdf_sha256.as_deref() == Some(hash) && !vault.blobs().has_pdf(hash)))
        {
            item.pdf_sha256 = Some(vault.blobs().put_pdf(data)?.0);
            item.page_count = pdf.pages.len() as u32;
            attached = true;
        }
        if previous.is_none() && page.classify {
            let cols = catalog.list_collections();
            match recommend(&item, &page.keywords, &cols, &items) {
                Suggestion::Existing(id, why) => {
                    item.collection_ids.push(id.to_owned());
                    reason = why;
                }
                Suggestion::Topic(name) => {
                    let root = match cols
                        .iter()
                        .find(|c| c.parent_id.is_none() && c.name == "网页导入")
                    {
                        Some(col) => col.id.clone(),
                        None => {
                            catalog
                                .create_collection(
                                    &new_id(),
                                    None,
                                    "网页导入",
                                    "folder",
                                    "#64748B",
                                    0,
                                )?
                                .id
                        }
                    };
                    let folder = catalog.create_collection(
                        &new_id(),
                        Some(&root),
                        name,
                        "folder",
                        "#64748B",
                        0,
                    )?;
                    item.collection_ids.push(folder.id);
                    reason = "topic";
                }
                Suggestion::None => {}
            }
        }
        let changed = previous != Some(&item);
        if changed {
            catalog.upsert_item(&item)?;
        }
        Ok((
            Saved {
                item_id: item.id,
                title: item.title,
                duplicate: previous.is_some(),
                has_pdf: item
                    .pdf_sha256
                    .as_deref()
                    .is_some_and(|s| vault.blobs().has_pdf(s)),
                attached,
                collection_ids: item.collection_ids,
                reason,
            },
            changed,
        ))
    })?;
    if saved.attached
        && let Some(pdf) = inspected
    {
        vault.update_pdf_page_count(&saved.item_id, pdf.pages.len() as u32)?;
        for (index, text) in pdf.extracted_page_texts {
            let _ = vault.index_pdf_page_text(&saved.item_id, index, &text);
        }
    }
    Ok(saved)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn web(title: &str) -> Capture {
        Capture {
            title: title.into(),
            url: format!("https://papers.example/{}", new_id()),
            classify: true,
            academic: true,
            ..Capture::default()
        }
    }

    #[test]
    fn bootstrap_only_when_confident_and_reuse_the_same_folder() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let vault = PasteVault::open(tmp.path())?;
        let mut opt_out = web("Humanoid Robot Balance");
        opt_out.classify = false;
        assert!(
            save_capture(&vault, opt_out, None)?
                .collection_ids
                .is_empty()
        );
        assert!(vault.get_collection_tree()?.is_empty());
        let first = save_capture(&vault, web("人形机器人的全身运动控制"), None)?;
        let second = save_capture(&vault, web("Humanoid Robotics"), None)?;
        assert_eq!(first.reason, "topic");
        assert_eq!(second.collection_ids, first.collection_ids);
        let tree = vault.get_collection_tree()?;
        assert_eq!(tree.len(), 1);
        assert_eq!(tree[0].children.len(), 1);
        assert_eq!(tree[0].children[0].collection.id, first.collection_ids[0]);
        assert_eq!(tree[0].children[0].collection.name, "人形机器人");
        Ok(())
    }

    #[test]
    fn respects_custom_subjects_aliases_similar_titles_and_ambiguity() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let vault = PasteVault::open(tmp.path())?;
        let vision = vault.create_collection(None, "VLM", "folder", "", 0)?;
        let robot = vault.create_collection(None, "人形", "folder", "", 1)?;
        let ocean = vault.create_collection(None, "海洋", "folder", "", 2)?;
        let mut article = web("Robot Balance");
        article.keywords = vec!["humanoids".into()];
        assert_eq!(
            save_capture(&vault, article, None)?.collection_ids,
            [robot.id]
        );
        let mut article = web("Grounded reasoning");
        article.abstract_text = "We train a vision-language model.".into();
        assert_eq!(
            save_capture(&vault, article, None)?.collection_ids,
            [vision.id]
        );
        let known = save_capture(&vault, web("Coral Reef Ecology"), None)?;
        vault.set_item_collection(&known.item_id, &ocean.id, true)?;
        let related = save_capture(&vault, web("Coral Reef Restoration"), None)?;
        assert_eq!(related.collection_ids, [ocean.id]);
        assert_eq!(related.reason, "similar");
        for title in [
            "VLM for Humanoid Manipulation",
            "Path Planning",
            "Sea levels",
        ] {
            assert!(
                save_capture(&vault, web(title), None)?
                    .collection_ids
                    .is_empty()
            );
        }
        assert_eq!(vault.get_collection_tree()?.len(), 3);
        Ok(())
    }

    #[test]
    fn duplicate_preserves_manual_changes_and_never_revives_trash() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let vault = PasteVault::open(tmp.path())?;
        let col = vault.create_collection(None, "VLM", "folder", "", 0)?;
        let mut page = web("My saved title");
        page.doi = "https://doi.org/10.1234/ABCD".into();
        let first = save_capture(&vault, page, None)?;
        vault.set_item_collection(&first.item_id, &col.id, true)?;
        vault.set_item_starred(&first.item_id, true)?;
        let update = || Capture {
            doi: "10.1234/abcd".into(),
            authors: vec!["Zhang, Ling".into()],
            ..web("Different title from a second publisher")
        };
        let second = save_capture(&vault, update(), None)?;
        assert!(second.duplicate);
        let item = vault.get_item(&second.item_id)?.unwrap();
        assert_eq!(item.title, first.title);
        assert_eq!(item.collection_ids, [col.id]);
        assert!(item.starred);
        assert_eq!(item.authors[0].given, "Ling");
        vault.delete_item(&first.item_id)?;
        assert!(
            save_capture(&vault, update(), None)
                .unwrap_err()
                .to_string()
                .contains("item_in_trash")
        );
        assert!(vault.list_all_items()?.is_empty());
        Ok(())
    }

    #[test]
    fn matches_arxiv_versions_and_rejects_local_sources_and_bad_attachments() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let vault = PasteVault::open(tmp.path())?;
        let mut page = web("Version one");
        page.url = "https://arxiv.org/abs/2501.00001v1".into();
        let first = save_capture(&vault, page, None)?;
        let mut page = web("Version two");
        page.arxiv_id = "arXiv:2501.00001v2".into();
        let path = tmp.path().join("bad.pdf");
        std::fs::write(&path, "%PDF-1.4 not a PDF")?;
        let saved = save_capture(&vault, page, Some(&path))?;
        assert_eq!(first.item_id, saved.item_id);
        assert!(!saved.has_pdf);
        let mut page = web("Do not allow");
        page.url = "file:///tmp/demo.pdf".into();
        assert!(save_capture(&vault, page, None).is_err());
        Ok(())
    }
}
