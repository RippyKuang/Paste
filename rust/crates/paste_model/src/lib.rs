pub mod canvas;
pub mod library;
pub mod spatial;
pub mod stroke_codec;

pub use canvas::*;
pub use library::*;
pub use spatial::*;
pub use stroke_codec::*;

/// Generate a time-ordered UUIDv7 string for stable, globally unique entity IDs.
pub fn new_id() -> String {
    uuid::Uuid::now_v7().to_string()
}

/// Current UTC Unix timestamp in milliseconds.
pub fn now_ms() -> i64 {
    chrono::Utc::now().timestamp_millis()
}
