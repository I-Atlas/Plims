//! Pull-based folder traversal. A page bounds filesystem work as well as result
//! count, so even a tree of empty or excluded folders yields to cancellation.
//! Dropping the cursor releases the open directory stack. No media is decoded.
use std::collections::HashSet;
use std::ffi::OsStr;
use std::os::unix::ffi::OsStrExt;
use std::path::{Component, Path, PathBuf};

use rustix::fs::{AtFlags, CWD, Dir, FileType, Mode, OFlags, openat, statat};

const MAX_DEPTH: usize = 64;
const MAX_PAGE: usize = 256;

#[cfg(target_os = "macos")]
const GENERATED: &str = "org.plims.generated";

/// Mark the verified, still-private inode before publication. This is only a
/// discovery hint, never permission to delete or replace a file. Some volumes
/// lack extended attributes, so standard names and known destinations also
/// remain excluded.
#[cfg(target_os = "macos")]
pub(crate) fn mark_generated(file: &std::fs::File) -> bool {
    use rustix::fs::{XattrFlags, fsetxattr};
    fsetxattr(file, GENERATED, b"1", XattrFlags::CREATE).is_ok()
}

fn generated(path: &Path) -> bool {
    if let Some(ext) = path.extension().and_then(OsStr::to_str)
        && matches!(ext, "webp" | "png" | "jpg" | "jpeg" | "mov" | "mp4")
        && let Some(stem) = path.file_stem().and_then(OsStr::to_str)
        && let Some((_, suffix)) = stem.rsplit_once(".plims")
        && (suffix.is_empty()
            || suffix.strip_prefix('-').is_some_and(|s| {
                (1..=2).contains(&s.len()) && s.bytes().all(|c| c.is_ascii_digit())
            }))
    {
        return true;
    }
    #[cfg(target_os = "macos")]
    {
        let mut stamp = [0];
        if rustix::fs::lgetxattr(path, GENERATED, &mut stamp) == Ok(1) && stamp == *b"1" {
            return true;
        }
    }
    false
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DiscoveryIssue {
    InvalidPath,
    Inaccessible,
    Duplicate,
    Symlink,
    Unsupported,
    DepthLimit,
}

impl DiscoveryIssue {
    pub fn code(self) -> &'static str {
        match self {
            Self::InvalidPath => "invalid_path",
            Self::Inaccessible => "inaccessible",
            Self::Duplicate => "duplicate_input",
            Self::Symlink => "symbolic_link",
            Self::Unsupported => "unsupported_entry",
            Self::DepthLimit => "depth_limit",
        }
    }
}

#[derive(Debug)]
pub struct Input {
    pub source: PathBuf,
    /// Relative to the selected root, without the file's own name.
    pub relative_directory: PathBuf,
    pub issue: Option<DiscoveryIssue>,
}

struct Folder {
    source: PathBuf,
    relative: PathBuf,
    entries: Dir,
}

pub struct Discovery {
    roots: std::vec::IntoIter<PathBuf>,
    folders: Vec<Folder>,
    excluded: HashSet<PathBuf>,
    seen: HashSet<PathBuf>,
}

impl Discovery {
    pub fn new(roots: Vec<PathBuf>, excluding: Vec<PathBuf>) -> Self {
        Self {
            roots: roots.into_iter(),
            folders: Vec::new(),
            excluded: excluding.into_iter().collect(),
            seen: HashSet::new(),
        }
    }

    pub fn is_done(&self) -> bool {
        self.roots.len() == 0 && self.folders.is_empty()
    }

    /// Empty pages are possible. Check is_done() after each page.
    pub fn next_page(&mut self, limit: usize) -> Vec<Input> {
        let mut page = Vec::new();
        for _ in 0..limit.clamp(1, MAX_PAGE) {
            if self.is_done() {
                break;
            }
            if let Some(input) = self.step() {
                page.push(input);
            }
        }
        page
    }

    fn step(&mut self) -> Option<Input> {
        let mut input = if let Some(folder) = self.folders.last_mut() {
            let Some(result) = folder.entries.read() else {
                self.folders.pop();
                return None;
            };
            let Ok(entry) = result else {
                let folder = self.folders.pop()?;
                return Some(Input {
                    source: folder.source,
                    relative_directory: folder.relative,
                    issue: Some(DiscoveryIssue::Inaccessible),
                });
            };
            let name = OsStr::from_bytes(entry.file_name().to_bytes());
            if matches!(name.to_str(), Some("." | ".." | ".DS_Store"))
                || name.as_bytes().starts_with(b"._")
            {
                return None;
            }
            let source = folder.source.join(name);
            if self.excluded.contains(&source) {
                return None;
            }
            Input {
                source,
                relative_directory: folder.relative.clone(),
                issue: None,
            }
        } else {
            // Strip trailing separators before checking the root with NOFOLLOW.
            let root = self.roots.next()?;
            let invalid = !root.is_absolute()
                || !plims_media::local_path(&root)
                || root.components().any(|c| c == Component::ParentDir);
            if invalid {
                return Some(Input {
                    source: root,
                    relative_directory: PathBuf::new(),
                    issue: Some(DiscoveryIssue::InvalidPath),
                });
            }
            Input {
                source: root.components().collect(),
                relative_directory: PathBuf::new(),
                issue: None,
            }
        };
        match self.visit(&input) {
            Ok(false) => return None,
            Ok(true) => {}
            Err(issue) => input.issue = Some(issue),
        }
        Some(input)
    }

    /// Use parent directory handles for all children. In particular a symlink
    /// substituted after statat cannot become a new directory to traverse.
    fn visit(&mut self, input: &Input) -> Result<bool, DiscoveryIssue> {
        use DiscoveryIssue::*;
        let path = &input.source;
        if path.to_str().is_none() {
            return Err(InvalidPath);
        }
        let (parent, name) = match self.folders.last() {
            Some(folder) => (
                folder.entries.fd().map_err(|_| Inaccessible)?,
                path.file_name().ok_or(InvalidPath)?,
            ),
            None => (CWD, path.as_os_str()),
        };
        let stat = statat(parent, name, AtFlags::SYMLINK_NOFOLLOW).map_err(|_| Inaccessible)?;
        match FileType::from_raw_mode(stat.st_mode) {
            FileType::Symlink => Err(Symlink),
            FileType::RegularFile => {
                if let Some(name) = path.file_name().and_then(OsStr::to_str)
                    && name.starts_with(".plims-")
                    && name.ends_with(".part")
                {
                    return Ok(false);
                }
                // A user can explicitly choose an earlier export as an input.
                if !self.folders.is_empty() && generated(path) {
                    return Ok(false);
                }
                if !self.seen.insert(path.clone()) {
                    return Err(Duplicate);
                }
                Ok(true)
            }
            FileType::Directory => {
                if self.folders.len() >= MAX_DEPTH {
                    return Err(DepthLimit);
                }
                if !self.seen.insert(path.clone()) {
                    return Err(Duplicate);
                }
                let flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::NOFOLLOW;
                let entries = openat(parent, name, flags, Mode::empty())
                    .and_then(Dir::new)
                    .map_err(|_| Inaccessible)?;
                let relative = if self.folders.is_empty() {
                    PathBuf::new()
                } else {
                    input.relative_directory.join(name)
                };
                self.folders.push(Folder {
                    source: path.clone(),
                    relative,
                    entries,
                });
                Ok(false)
            }
            _ => Err(Unsupported),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::os::unix::fs::symlink;
    use tempfile::tempdir;

    fn collect(mut cursor: Discovery) -> Vec<Input> {
        let mut rows = Vec::new();
        while !cursor.is_done() {
            rows.extend(cursor.next_page(7));
        }
        rows
    }

    #[test]
    fn large_tree_is_paged_and_can_be_abandoned() {
        let tree = tempdir().unwrap();
        let root = tree.path();
        for n in 0..10 {
            let folder = root.join(format!("группа {n}/north"));
            fs::create_dir_all(&folder).unwrap();
            for index in 0..100 {
                fs::write(folder.join(format!("{index}.png")), b"untouched").unwrap();
            }
        }
        let start = || Discovery::new(vec![root.to_owned()], vec![]);
        let mut interrupted = start();
        assert!(interrupted.next_page(1).is_empty());
        assert!(!interrupted.is_done());
        let first = interrupted.next_page(usize::MAX);
        assert!(!first.is_empty() && first.len() <= MAX_PAGE);
        assert!(!interrupted.is_done());
        drop(interrupted);

        let rows = collect(start());
        assert_eq!(rows.len(), 1000);
        for row in rows {
            assert_eq!(row.issue, None);
            assert_eq!(
                row.source.parent().unwrap(),
                root.join(&row.relative_directory)
            );
            assert_eq!(fs::read(row.source).unwrap(), b"untouched");
        }
    }

    #[test]
    fn repeat_paths_missing_files_and_cycles_have_isolated_outcomes() {
        let tree = tempdir().unwrap();
        let root = tree.path();
        let a = root.join("a");
        let b = root.join("b");
        fs::create_dir(&a).unwrap();
        fs::create_dir(&b).unwrap();
        fs::write(a.join("same.png"), b"a").unwrap();
        fs::write(b.join("same.png"), b"b").unwrap();
        symlink(root, a.join("cycle")).unwrap();
        symlink(root.join("absent"), b.join("broken")).unwrap();
        let rows = collect(Discovery::new(
            vec![
                root.to_owned(),
                a.join("same.png"),
                b.clone(),
                root.join("missing"),
                "/dev/null".into(),
                a.join("cycle/"),
                root.join("../outside"),
                "https://invalid/image".into(),
            ],
            vec![],
        ));
        let counts = |issue| rows.iter().filter(|row| row.issue == issue).count();
        assert_eq!(counts(None), 2);
        assert_eq!(counts(Some(DiscoveryIssue::Symlink)), 3);
        assert_eq!(counts(Some(DiscoveryIssue::Duplicate)), 2);
        assert_eq!(counts(Some(DiscoveryIssue::Inaccessible)), 1);
        assert_eq!(counts(Some(DiscoveryIssue::InvalidPath)), 2);
        assert_eq!(counts(Some(DiscoveryIssue::Unsupported)), 1);
    }

    #[test]
    fn excluded_outputs_and_stages_do_not_hide_explicit_inputs() {
        let tree = tempdir().unwrap();
        let root = tree.path();
        let out = root.join("out");
        fs::create_dir(&out).unwrap();
        for name in [
            ".DS_Store",
            "._input.png",
            ".plims-test.part",
            "input.plims.webp",
            "name.plims-97.jpg",
            "previous.png",
            "out/custom.png",
            "input.plims-work.png",
            "other.txt",
        ] {
            fs::write(root.join(name), b"data").unwrap();
        }
        let rows = collect(Discovery::new(
            vec![root.to_owned(), root.join("input.plims.webp")],
            vec![out, root.join("previous.png"), root.to_owned()],
        ));
        assert_eq!(rows.len(), 3);
        assert!(
            rows.iter()
                .all(|row| row.issue.is_none() && row.relative_directory.as_os_str().is_empty())
        );
        for name in ["input.plims-work.png", "other.txt", "input.plims.webp"] {
            assert!(rows.iter().any(|row| row.source == root.join(name)));
        }
    }

    #[test]
    fn directory_depth_limit_preserves_siblings() {
        let tree = tempdir().unwrap();
        let root = tree.path();
        fs::create_dir_all(root.join("x/".repeat(MAX_DEPTH))).unwrap();
        fs::write(root.join("input"), b"data").unwrap();
        let rows = collect(Discovery::new(vec![root.to_owned()], vec![]));
        assert_eq!(rows.len(), 2);
        assert!(
            rows.iter()
                .any(|row| row.issue == Some(DiscoveryIssue::DepthLimit))
        );
        assert!(rows.iter().any(|row| row.issue.is_none()));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn custom_named_export_is_marked_before_publication() {
        use crate::catalog::{Catalog, Selection};
        use crate::jobs::{Engine, Limits, Origin, Outcome};
        use crate::output::Destination;
        let tree = tempdir().unwrap();
        let state = tempdir().unwrap();
        let root = tree.path();
        let source = root.join("photo.png");
        let original = include_bytes!("../../../specs/fixtures/corners.png");
        fs::write(&source, original).unwrap();
        let engine = Engine::new(Limits::default(), state.path().into()).unwrap();
        let report = engine
            .submit(
                Origin::Drop,
                vec![source.clone()],
                &Catalog::builtin(),
                Selection::Id("web-ready"),
                Destination::configured(None, Some("{name}-web.{ext}")).unwrap(),
            )
            .unwrap()
            .wait();
        assert!(matches!(
            report.items[0].outcome,
            Some(Outcome::Published { .. })
        ));
        assert!(generated(&root.join("photo-web.webp")));
        let rows = collect(Discovery::new(vec![root.to_owned()], vec![]));
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].source, source);
        assert_eq!(fs::read(source).unwrap(), original);
    }
}
