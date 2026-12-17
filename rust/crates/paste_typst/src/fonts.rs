use std::collections::HashSet;
use std::sync::OnceLock;
use typst::foundations::Bytes;
use typst::text::{Font, FontBook};
use typst::utils::LazyHash;

pub struct FontRegistry {
    pub book: LazyHash<FontBook>,
    pub fonts: Vec<Font>,
    pub cjk_families: Vec<String>,
}

static REGISTRY: OnceLock<FontRegistry> = OnceLock::new();

pub fn global_fonts() -> &'static FontRegistry {
    REGISTRY.get_or_init(FontRegistry::load)
}

impl FontRegistry {
    fn load() -> Self {
        let mut book = FontBook::new();
        let mut fonts = Vec::new();
        let mut seen_keys: HashSet<(String, u16, bool)> = HashSet::new();

        // 1. Embedded typst-assets fonts (New Computer Modern Math, Libertinus Serif, DejaVu Sans Mono)
        for data in typst_assets::fonts() {
            let bytes = Bytes::new(data);
            for font in Font::iter(bytes) {
                let info = font.info();
                let key = (
                    info.family.to_lowercase(),
                    info.variant.weight.to_number(),
                    matches!(info.variant.style, typst::text::FontStyle::Italic),
                );
                if seen_keys.insert(key) {
                    book.push(info.clone());
                    fonts.push(font);
                }
            }
        }

        // 2. Discover OS system fonts (focused on CJK + clean sans/serif fallbacks to keep RAM lean)
        let mut db = fontdb::Database::new();
        db.load_system_fonts();
        #[cfg(target_os = "android")]
        {
            for dir in ["/system/fonts", "/product/fonts", "/vendor/fonts"] {
                if std::path::Path::new(dir).exists() {
                    db.load_fonts_dir(dir);
                }
            }
        }

        let preferred_cjk_keywords = [
            "noto sans cjk",
            "noto serif cjk",
            "noto sans sc",
            "noto serif sc",
            "source han",
            "wenquanyi",
            "ar pl",
            "droid sans fallback",
            "pingfang",
            "hiragino",
            "microsoft yahei",
            "simsun",
            "simhei",
            "sarasa",
            "lxgw",
            "harmonyos",
            "mi sans",
            "misans",
            "oppo sans",
            "sec cjk",
            "cjk",
        ];

        let mut cjk_families = Vec::new();
        let mut loaded_paths: HashSet<std::path::PathBuf> = HashSet::new();

        // First pass: load up to 12 CJK font files for crisp offline Chinese/Japanese/Korean rendering
        for face in db.faces() {
            if loaded_paths.len() >= 12 {
                break;
            }
            let fam_lower = face
                .families
                .first()
                .map(|(n, _)| n.to_lowercase())
                .unwrap_or_default();
            let is_cjk = preferred_cjk_keywords
                .iter()
                .any(|kw| fam_lower.contains(kw));
            if !is_cjk {
                continue;
            }

            if let fontdb::Source::File(ref path) = face.source {
                if !loaded_paths.insert(path.clone()) {
                    continue;
                }
                if let Ok(raw) = std::fs::read(path) {
                    let bytes = Bytes::new(raw);
                    for font in Font::iter(bytes) {
                        let info = font.info();
                        let fam = info.family.clone();
                        let key = (
                            fam.to_lowercase(),
                            info.variant.weight.to_number(),
                            matches!(info.variant.style, typst::text::FontStyle::Italic),
                        );
                        if seen_keys.insert(key) {
                            if !cjk_families.contains(&fam) {
                                cjk_families.push(fam);
                            }
                            book.push(info.clone());
                            fonts.push(font);
                        }
                    }
                }
            }
        }

        Self {
            book: LazyHash::new(book),
            fonts,
            cjk_families,
        }
    }
}
