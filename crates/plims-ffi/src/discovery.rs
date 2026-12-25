//! One pull at a time, independent of the shared desktop job queue.
use std::sync::{Arc, Mutex};

use plims_core::discovery::Discovery;

#[derive(uniffi::Record)]
pub struct DiscoveredInput {
    pub source: String,
    pub relative_directory: String,
    pub issue: Option<String>,
}

#[derive(uniffi::Object)]
pub struct BatchDiscovery {
    cursor: Mutex<Discovery>,
}

#[uniffi::export]
impl BatchDiscovery {
    #[uniffi::constructor]
    pub fn new(roots: Vec<String>, excluding: Vec<String>) -> Arc<Self> {
        Arc::new(Self {
            cursor: Mutex::new(Discovery::new(
                roots.into_iter().map(Into::into).collect(),
                excluding.into_iter().map(Into::into).collect(),
            )),
        })
    }

    /// A page can be empty in the middle of a scan. Check is_done and check
    /// cancellation between calls, including when no files were returned.
    pub fn next_page(&self, limit: u32) -> Vec<DiscoveredInput> {
        self.cursor
            .lock()
            .unwrap()
            .next_page(limit as usize)
            .into_iter()
            .map(|input| DiscoveredInput {
                source: input.source.to_string_lossy().into_owned(),
                relative_directory: input.relative_directory.to_string_lossy().into_owned(),
                issue: input.issue.map(|issue| issue.code().to_owned()),
            })
            .collect()
    }

    pub fn is_done(&self) -> bool {
        self.cursor.lock().unwrap().is_done()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bridge_preserves_issues_and_never_uses_an_empty_page_as_eof() {
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .parent()
            .unwrap()
            .join("specs/fixtures");
        let cursor = BatchDiscovery::new(
            vec![root.to_str().unwrap().to_owned(), "not-a-path".into()],
            vec![],
        );
        assert!(cursor.next_page(1).is_empty());
        assert!(!cursor.is_done());
        let mut inputs = Vec::new();
        while !cursor.is_done() {
            inputs.extend(cursor.next_page(2));
        }
        assert!(inputs.iter().any(|row| row.source.ends_with("/corners.png")
            && row.issue.is_none()
            && row.relative_directory.is_empty()));
        assert_eq!(
            inputs.last().unwrap().issue.as_deref(),
            Some("invalid_path")
        );
        assert!(cursor.next_page(1).is_empty());
    }
}
