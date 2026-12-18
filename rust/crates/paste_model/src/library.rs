use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Author {
    pub given: String,
    pub family: String,
}

impl Author {
    pub fn display_name(&self) -> String {
        if self.given.is_empty() {
            self.family.clone()
        } else if self.family.is_empty() {
            self.given.clone()
        } else {
            format!("{} {}", self.given, self.family)
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum ItemType {
    #[default]
    Article,
    Inproceedings,
    Preprint,
    Book,
    Thesis,
    Report,
    Note,
    Misc,
}

impl ItemType {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Article => "article",
            Self::Inproceedings => "inproceedings",
            Self::Preprint => "preprint",
            Self::Book => "book",
            Self::Thesis => "thesis",
            Self::Report => "report",
            Self::Note => "note",
            Self::Misc => "misc",
        }
    }

    pub fn from_str_lossy(s: &str) -> Self {
        match s.to_ascii_lowercase().as_str() {
            "article" | "journalarticle" => Self::Article,
            "inproceedings" | "conferencepaper" | "proceedings" => Self::Inproceedings,
            "preprint" | "arxiv" => Self::Preprint,
            "book" | "booksection" => Self::Book,
            "thesis" | "phdthesis" | "mastersthesis" => Self::Thesis,
            "report" | "techreport" => Self::Report,
            "note" => Self::Note,
            _ => Self::Misc,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum ReadingStatus {
    #[default]
    Unread,
    Reading,
    Read,
    Reproducing,
    Reproduced,
}

impl ReadingStatus {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Unread => "unread",
            Self::Reading => "reading",
            Self::Read => "read",
            Self::Reproducing => "reproducing",
            Self::Reproduced => "reproduced",
        }
    }

    pub fn from_str_lossy(s: &str) -> Self {
        match s.to_ascii_lowercase().as_str() {
            "reading" => Self::Reading,
            "read" => Self::Read,
            "reproducing" => Self::Reproducing,
            "reproduced" => Self::Reproduced,
            _ => Self::Unread,
        }
    }
}

/// A paper matched by DOI or title may carry more than one Zotero source key.
pub fn zotero_keys(extra_bibtex: &str) -> impl Iterator<Item = &str> {
    extra_bibtex
        .lines()
        .filter_map(|line| line.trim().strip_prefix("zotero_key:"))
        .map(str::trim)
        .filter(|key| !key.is_empty())
}

/// Core bibliographic literature item.
/// Physical PDF is decoupled via immutable `pdf_sha256` content address.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Item {
    pub id: String,
    pub pdf_sha256: Option<String>,
    pub page_count: u32,
    pub citekey: String,
    pub item_type: ItemType,
    pub title: String,
    pub authors: Vec<Author>,
    pub year: Option<i32>,
    pub venue: String,
    pub doi: Option<String>,
    pub arxiv_id: Option<String>,
    pub abstract_text: String,
    pub url: Option<String>,
    pub reading_status: ReadingStatus,
    pub starred: bool,
    pub rating: u8,
    pub extra_bibtex: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted: bool,
    /// Hydrated logical memberships (not duplicated physically).
    #[serde(default)]
    pub collection_ids: Vec<String>,
    #[serde(default)]
    pub tag_ids: Vec<String>,
}

impl Item {
    pub fn new(id: String, title: String) -> Self {
        let now = crate::now_ms();
        Self {
            id,
            pdf_sha256: None,
            page_count: 0,
            citekey: String::new(),
            item_type: ItemType::Article,
            title,
            authors: Vec::new(),
            year: None,
            venue: String::new(),
            doi: None,
            arxiv_id: None,
            abstract_text: String::new(),
            url: None,
            reading_status: ReadingStatus::Unread,
            starred: false,
            rating: 0,
            extra_bibtex: String::new(),
            created_at: now,
            updated_at: now,
            deleted: false,
            collection_ids: Vec::new(),
            tag_ids: Vec::new(),
        }
    }

    /// Generate a canonical BibTeX citekey such as `vaswani2017attention`.
    pub fn generate_citekey(&self) -> String {
        let first_author = self
            .authors
            .first()
            .map(|a| {
                if !a.family.is_empty() {
                    a.family.as_str()
                } else {
                    a.given.as_str()
                }
            })
            .unwrap_or("paper");
        let author_slug: String = first_author
            .chars()
            .filter(|c| c.is_ascii_alphanumeric())
            .collect::<String>()
            .to_ascii_lowercase();
        let author_part = if author_slug.is_empty() {
            "paper".to_string()
        } else {
            author_slug
        };
        let year_part = self
            .year
            .map(|y| y.to_string())
            .unwrap_or_else(|| "nd".to_string());
        let title_word = self
            .title
            .split(|c: char| !c.is_ascii_alphanumeric())
            .find(|w| {
                w.len() >= 3
                    && !matches!(
                        w.to_ascii_lowercase().as_str(),
                        "the" | "and" | "for" | "with" | "from" | "via" | "using"
                    )
            })
            .unwrap_or("doc")
            .to_ascii_lowercase();
        format!("{author_part}{year_part}{title_word}")
    }
}

/// Logical hierarchical collection (Zotero-style).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Collection {
    pub id: String,
    pub parent_id: Option<String>,
    pub name: String,
    pub icon: String,
    pub color: String,
    pub sort_order: i32,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CollectionTreeNode {
    pub collection: Collection,
    pub item_count: u32,
    pub children: Vec<CollectionTreeNode>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Tag {
    pub id: String,
    pub name: String,
    pub color: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct FilterQuery {
    pub text: Option<String>,
    pub collection_id: Option<String>,
    #[serde(default = "default_true")]
    pub include_subcollections: bool,
    #[serde(default)]
    pub tag_ids: Vec<String>,
    #[serde(default)]
    pub statuses: Vec<ReadingStatus>,
    pub starred_only: Option<bool>,
    pub year_from: Option<i32>,
    pub year_to: Option<i32>,
    pub unfiled_only: Option<bool>,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SmartFilter {
    pub id: String,
    pub name: String,
    pub icon: String,
    pub query: FilterQuery,
    pub sort_order: i32,
}

/// Bidirectional cross-document reference / wiki link.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocLink {
    pub id: String,
    pub src_item_id: String,
    pub src_block_id: Option<String>,
    pub dst_item_id: String,
    pub dst_page: Option<u32>,
    pub label: String,
    pub created_at: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchHit {
    pub item_id: String,
    pub source: String, // "library" | "note" | "pdf"
    pub block_id: Option<String>,
    pub page_index: Option<u32>,
    pub snippet: String,
    pub score: f64,
}
