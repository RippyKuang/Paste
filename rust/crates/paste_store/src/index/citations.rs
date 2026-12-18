//! Local, derived citations. Only reference text is cached: matches depend on
//! the current catalog and must not turn into user-authored CRDT links.
use super::IndexDb;
use crate::PasteVault;
use aho_corasick::{AhoCorasick, MatchKind};
use anyhow::Result;
use regex::Regex;
use serde::Serialize;
use std::collections::{BTreeMap, HashMap};
use std::sync::LazyLock;
use unicode_normalization::UnicodeNormalization;

#[derive(Debug)]
struct Paper {
    id: String,
    sha: Option<String>,
    title: String,
    doi: Option<String>,
    arxiv: Option<String>,
    url: Option<String>,
}

pub(super) struct Catalog {
    papers: Vec<Paper>,
    matcher: Matcher,
}

#[derive(Debug, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Citation {
    pub source_id: String,
    pub target_id: String,
    pub via: &'static str,
}

#[derive(Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CitationBatch {
    pub edges: Vec<Citation>,
    pub pending: Vec<String>,
    pub no_references: Vec<String>,
}

impl IndexDb {
    fn papers(&self) -> Result<Vec<Paper>> {
        let mut stmt = self.conn.prepare(
            "SELECT id, pdf_sha256, title, doi, arxiv_id, url FROM items
             WHERE deleted = 0 AND item_type != 'note'",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(Paper {
                id: r.get(0)?,
                sha: r.get(1)?,
                title: r.get(2)?,
                doi: r.get(3)?,
                arxiv: r.get(4)?,
                url: r.get(5)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    fn bibliography(&self, sha: &str) -> Result<Option<String>> {
        use rusqlite::OptionalExtension;
        let mut stmt = self
            .conn
            .prepare_cached("SELECT body FROM pdf_bibliographies WHERE sha256 = ?1")?;
        Ok(stmt.query_row([sha], |r| r.get(0)).optional()?)
    }

    fn cache_bibliography(&self, sha: &str, body: &str) -> Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO pdf_bibliographies(sha256,body)
             SELECT ?1, ?2 WHERE EXISTS (SELECT 1 FROM items WHERE pdf_sha256 = ?1)",
            [sha, body],
        )?;
        Ok(())
    }

    fn indexed_pages(&self, id: &str) -> Result<String> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT text_content FROM pdf_text_pages WHERE item_id = ?1 ORDER BY page_index",
        )?;
        let rows = stmt.query_map([id], |r| r.get::<_, String>(0))?;
        Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?.join("\n"))
    }
}

impl PasteVault {
    /// The initial pass resolves cached PDFs and requests the remaining local
    /// hashes from PDFium. Subsequent batches only process newly extracted text.
    pub fn library_citations(
        &self,
        texts: Option<HashMap<String, String>>,
    ) -> Result<CitationBatch> {
        // Each catalog revision owns one matcher. Building it must not hold
        // the SQLite lock, even when the user has thousands of papers.
        let slot = self.with_index(|db| Ok(db.citation_catalog.clone()))?;
        let Catalog { papers, matcher } = if let Some(catalog) = slot.get() {
            catalog
        } else {
            let papers = self.with_index(IndexDb::papers)?;
            let matcher = Matcher::new(&papers)?;
            slot.get_or_init(|| Catalog { papers, matcher })
        };
        let mut result = CitationBatch::default();
        for (i, paper) in papers.iter().enumerate() {
            // Keep parsing and matching outside the SQLite lock.
            let refs = if let Some(texts) = &texts {
                let Some(sha) = &paper.sha else { continue };
                let Some(raw) = texts.get(sha) else { continue };
                let refs = bibliography(raw);
                self.with_index(|db| db.cache_bibliography(sha, &refs))?;
                refs
            } else {
                let cached = match &paper.sha {
                    Some(sha) => self.with_index(|db| db.bibliography(sha))?,
                    None => None,
                };
                if let Some(body) = cached {
                    body
                } else if let Some(sha) = &paper.sha {
                    // Never attribute an earlier attachment's page index to a
                    // different, as yet undownloaded PDF after a sync.
                    if self.blobs().has_pdf(sha) {
                        result.pending.push(sha.clone());
                    } else {
                        result.no_references.push(paper.id.clone());
                    }
                    continue;
                } else {
                    bibliography(&self.with_index(|db| db.indexed_pages(&paper.id))?)
                }
            };
            if refs.is_empty() {
                result.no_references.push(paper.id.clone());
                continue;
            }
            for (target, via) in matcher.matches(&refs) {
                if i == target || (paper.sha.is_some() && paper.sha == papers[target].sha) {
                    continue;
                }
                result.edges.push(Citation {
                    source_id: paper.id.clone(),
                    target_id: papers[target].id.clone(),
                    via,
                });
            }
        }
        Ok(result)
    }
}

// Match headings on their own line, including numbered and spaced headings.
// A title mentioned in the introduction is not evidence of a citation.
fn bibliography(raw: &str) -> String {
    static HEADING: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            r"(?im)^[ \t]*(?:[0-9IVX.]+[.)]?[ \t]*)?",
            r"(?:references|bibliography|works cited|literature cited|引用文献|参考资料|",
            r"参[ \t]*考[ \t]*文[ \t]*献|r e f e r e n c e s)",
            r"[ \t.]*(?:$|:|\[\d+\])"
        ))
        .unwrap()
    });
    static NEXT: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            r"(?im)^[ \t]*(?:appendix(?:[ \t]+[A-Z0-9])?|appendices|",
            r"supplementary materials?|acknowledg(?:e)?ments?|附录|致谢)(?:[ \t]*$|[:.])"
        ))
        .unwrap()
    });
    static NUMBERED: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(?m)^[ \t]*\[(\d{1,3})\][ \t]*\p{L}").unwrap());
    let text = raw
        .replace("\r\n", "\n")
        .replace('\r', "\n")
        .nfkc()
        .collect::<String>();
    let body = if let Some(heading) = HEADING.find(&text) {
        &text[heading.end()..]
    } else {
        // A cropped/missing heading is common. Require a numbered list with
        // consecutive labels instead of searching the entire article.
        let mut entries = NUMBERED.captures_iter(&text);
        let Some(first) = entries.find(|c| &c[1] == "1") else {
            return String::new();
        };
        if !entries.any(|c| &c[1] == "2") {
            return String::new();
        }
        &text[first.get(0).unwrap().start()..]
    };
    let end = NEXT.find(body).map_or(body.len(), |m| m.start());
    body[..end].trim().to_owned()
}

static DOI: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\b10\.\d{4,9}/[-._;()/:a-z0-9]+").unwrap());
static ARXIV: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
        r"(?i)(?:arxiv[\s:]+|arxiv\.org/(?:abs|pdf)/|10\.48550/arxiv\.)",
        r"(\d{4}\.\d{4,5}|[a-z-]+(?:\.[a-z]{2})?/\d{7})(?:v\d+)?\b"
    ))
    .unwrap()
});

fn doi_key(raw: &str) -> String {
    let mut value = raw.trim_end_matches(['.', ';', ':']);
    if value.ends_with(')') && value.matches(')').count() > value.matches('(').count() {
        value = &value[..value.len() - 1];
    }
    value.to_ascii_lowercase()
}

fn title_key(raw: &str) -> String {
    raw.nfkd()
        .filter(|c| c.is_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}

// Ambiguous metadata (e.g. two records with the same title) must not link
// a reference to an arbitrary record. A unique DOI can still resolve it.
type Lookup = HashMap<String, Option<usize>>;
fn register(keys: &mut Lookup, key: String, index: usize) {
    let entry = keys.entry(key).or_insert(Some(index));
    if *entry != Some(index) {
        *entry = None;
    }
}

struct Matcher {
    dois: Lookup,
    arxivs: Lookup,
    titles: AhoCorasick,
    owners: Vec<usize>,
}

impl Matcher {
    fn new(papers: &[Paper]) -> Result<Self> {
        let mut dois = Lookup::new();
        let mut arxivs = Lookup::new();
        let mut titles = Lookup::new();
        for (i, paper) in papers.iter().enumerate() {
            let title = title_key(paper.title.strip_suffix(".pdf").unwrap_or(&paper.title));
            // Avoid short, generic fragments. CJK titles use more bytes per character.
            if title.len() >= 10 && title.chars().count() >= 5 {
                register(&mut titles, title, i);
            }
            for value in [paper.doi.as_deref(), paper.url.as_deref()]
                .into_iter()
                .flatten()
            {
                if let Some(id) = DOI.find(value) {
                    register(&mut dois, doi_key(id.as_str()), i);
                }
            }
            for value in [
                paper.arxiv.as_deref(),
                paper.url.as_deref(),
                paper.doi.as_deref(),
            ]
            .into_iter()
            .flatten()
            {
                if let Some(id) = ARXIV.captures(&format!("arXiv:{value}")) {
                    register(&mut arxivs, id[1].to_ascii_lowercase(), i);
                }
            }
        }
        let (patterns, owners): (Vec<_>, Vec<_>) = titles
            .into_iter()
            .filter_map(|(title, owner)| Some((title, owner?)))
            .unzip();
        // One scan per bibliography, regardless of how many titles are in the library.
        let titles = AhoCorasick::builder()
            .match_kind(MatchKind::LeftmostLongest)
            .build(patterns)?;
        Ok(Self {
            dois,
            arxivs,
            titles,
            owners,
        })
    }

    fn matches(&self, refs: &str) -> BTreeMap<usize, &'static str> {
        static WRAP: LazyLock<Regex> =
            LazyLock::new(|| Regex::new(r"([/-])[ \t]*\n[ \t]*").unwrap());
        let mut found = BTreeMap::new();
        for m in self.titles.find_iter(&title_key(refs)) {
            found.insert(self.owners[m.pattern().as_usize()], "title");
        }
        let ids = WRAP.replace_all(refs, "$1");
        for m in ARXIV.captures_iter(&ids) {
            if let Some(Some(i)) = self.arxivs.get(&m[1].to_ascii_lowercase()) {
                found.insert(*i, "arxiv");
            }
        }
        for m in DOI.find_iter(&ids) {
            if let Some(Some(i)) = self.dois.get(&doi_key(m.as_str())) {
                found.insert(*i, "doi");
            }
        }
        found
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use paste_model::{Item, ItemType};

    #[test]
    fn bibliography_only_with_wrapped_titles_and_identifiers() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let vault = PasteVault::open(dir.path())?;
        let mut doi = Item::new("doi".into(), "An earlier study".into());
        doi.doi = Some("https://doi.org/10.1234/ABC-xyz".into());
        let mut arxiv = Item::new("arxiv".into(), "A preprint".into());
        arxiv.arxiv_id = Some("2310.12345v1".into());
        let mut note = Item::new("note".into(), "Personal notes".into());
        note.item_type = ItemType::Note;
        for item in [
            doi,
            arxiv,
            note,
            Item::new("src".into(), "The citing paper".into()),
            Item::new("other".into(), "Unrelated background".into()),
            Item::new("cn".into(), "机器人路径规划".into()),
            Item::new("en".into(), "Efficient Self-Supervised Learning".into()),
        ] {
            vault.upsert_item(item)?;
        }
        vault.index_pdf_page_text(
            "src",
            7,
            "We read Unrelated background.\r\nVII. REFERENCES\r\n\
            [1] An earlier study. doi:10.1234/\r\nabc-xyz.\n\
            [2] B, arXiv:2310.12345v4. https://arxiv.org/abs/2310.12345\n\
            [3] C, Efﬁcient self-super-\nvised",
        )?;
        vault.index_pdf_page_text(
            "src",
            8,
            "Learning. [4] 机器人 路径规划.\n\
            The citing paper. Personal notes.\nAppendix A\nUnrelated background",
        )?;
        let mut edges = vault.library_citations(None)?.edges;
        edges.sort_by(|a, b| a.target_id.cmp(&b.target_id));
        let results: Vec<_> = edges
            .iter()
            .map(|e| (e.source_id.as_str(), e.target_id.as_str(), e.via))
            .collect();
        assert_eq!(
            results,
            [
                ("src", "arxiv", "arxiv"),
                ("src", "cn", "title"),
                ("src", "doi", "doi"),
                ("src", "en", "title")
            ]
        );
        assert!(vault.get_item_links("src").outgoing.is_empty());
        Ok(())
    }

    #[test]
    fn cached_bibliography_rematches_after_catalog_changes_and_restart() -> Result<()> {
        let dir = tempfile::tempdir()?;
        let vault = PasteVault::open(dir.path())?;
        let mut source = Item::new("s".into(), "S".into());
        let (sha, _) = vault.blobs().put_pdf(b"old pdf")?;
        source.pdf_sha256 = Some(sha.clone());
        vault.upsert_item(source.clone())?;
        assert_eq!(vault.library_citations(None)?.pending, [sha.clone()]);
        let text = "参考文献\n[1] Attention Is All You Need.";
        assert!(
            vault
                .library_citations(Some(HashMap::from([(sha, text.to_string())])))?
                .edges
                .is_empty()
        );
        drop(vault);

        let vault = PasteVault::open(dir.path())?;
        let title = "Attention is all you need";
        vault.upsert_item(Item::new("t".into(), title.into()))?;
        assert_eq!(vault.library_citations(None)?.edges[0].target_id, "t");
        vault.upsert_item(Item::new("t2".into(), title.into()))?;
        assert!(vault.library_citations(None)?.edges.is_empty());
        vault.delete_item("t2")?;
        assert_eq!(vault.library_citations(None)?.edges.len(), 1);
        vault.delete_item("s")?;
        assert!(vault.library_citations(None)?.edges.is_empty());
        vault.restore_item("s")?;
        let (new_sha, _) = vault.blobs().put_pdf(b"new pdf")?;
        source.pdf_sha256 = Some(new_sha.clone());
        vault.upsert_item(source)?;
        let update = vault.library_citations(None)?;
        assert_eq!(update.pending, [new_sha]);
        assert!(update.edges.is_empty());
        Ok(())
    }

    #[test]
    fn headings_and_numbered_entries_are_required() {
        assert!(
            bibliography("Other mentions of references in the abstract.\n[1] An example")
                .is_empty()
        );
        assert_eq!(
            bibliography("2. Bibliography\nExample\n附录\nMore"),
            "Example"
        );
        assert_eq!(
            bibliography("Body\n[1] A. One.\n[2] B. Two."),
            "[1] A. One.\n[2] B. Two."
        );
    }
}
