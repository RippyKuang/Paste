pub mod canvas;
pub mod catalog;
mod pages;

pub use canvas::CanvasCrdt;
pub use catalog::CatalogCrdt;
pub use loro::{ExportMode, VersionVector};

pub fn vv_equals(a: &VersionVector, b: &VersionVector) -> bool {
    a.includes_vv(b) && b.includes_vv(a)
}
