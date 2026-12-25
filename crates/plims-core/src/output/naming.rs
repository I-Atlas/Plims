//! Names are data, never paths provided to an encoder. Preview and commit use the
//! same expansion and suffixes. Only commit creates folders or claims a name.
use std::collections::HashSet;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use super::{Destination, OutputError};
use crate::catalog::Format;
use crate::images::codec;
use plims_media::local_path;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct NameTemplate {
    stem: Option<String>,
    // Literal input directories must never be expanded as template tokens.
    folders: PathBuf,
}

impl NameTemplate {
    pub fn parse(template: &str) -> Result<Self, OutputError> {
        // Require the encoder's extension at the end. Bound depth and length
        // before any expansion, and freeze the UTC export month at submission.
        if template.len() > 512 || template.split('/').count() > 4 {
            return Err(OutputError::InvalidTemplate);
        }
        let stem = template
            .strip_suffix(".{ext}")
            .ok_or(OutputError::InvalidTemplate)?;
        let days = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|_| OutputError::InvalidTemplate)?
            .as_secs()
            / 86_400;
        let (year, month) = year_month(days).ok_or(OutputError::InvalidTemplate)?;
        let stem = stem
            .replace("{year}", &format!("{year:04}"))
            .replace("{month}", &format!("{month:02}"));
        let test = stem
            .replace("{name}", "photo")
            .replace("{width}", "1")
            .replace("{height}", "1");
        if test.contains(['{', '}']) || !safe_stem(&test) {
            return Err(OutputError::InvalidTemplate);
        }
        Ok(Self {
            stem: Some(stem),
            folders: PathBuf::new(),
        })
    }
}

fn year_month(mut days: u64) -> Option<(u32, u32)> {
    for year in 1970..=9999u32 {
        let leap =
            year.is_multiple_of(4) && (!year.is_multiple_of(100) || year.is_multiple_of(400));
        let length = 365 + u64::from(leap);
        if days < length {
            let feb = 28 + u64::from(leap);
            let months = [31, feb, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
            for (i, n) in months.into_iter().enumerate() {
                if days < n {
                    return Some((year, i as u32 + 1));
                }
                days -= n;
            }
        }
        days -= length;
    }
    None
}

fn safe_stem(stem: &str) -> bool {
    stem.split('/').all(|part| {
        !part.trim().is_empty()
            && !matches!(part, "." | "..")
            && part.len() <= 247 // room for -99.webp
            && !part.contains(['\\', ':'])
            && !part.chars().any(char::is_control)
    })
}

pub(super) struct Name {
    pub folders: PathBuf,
    stem: OsString,
    extension: &'static str,
}

impl Name {
    pub fn expand(
        source: &Path,
        template: Option<&NameTemplate>,
        width: u32,
        height: u32,
        extension: &'static str,
    ) -> Result<Self, OutputError> {
        let stem = source.file_stem().ok_or(OutputError::InvalidDestination)?;
        let folders = template.map_or_else(PathBuf::new, |t| t.folders.clone());
        if let Some(pattern) = template.and_then(|t| t.stem.as_ref()) {
            if stem.len() > 255 {
                return Err(OutputError::InvalidTemplate);
            }
            // Insert the original stem last. Braces in a filename are literals.
            let expanded = pattern
                .replace("{width}", &width.to_string())
                .replace("{height}", &height.to_string())
                .replace(
                    "{name}",
                    stem.to_str().ok_or(OutputError::InvalidDestination)?,
                );
            if !safe_stem(&expanded) {
                return Err(OutputError::InvalidTemplate);
            }
            let path = Path::new(&expanded);
            Ok(Self {
                folders: folders.join(path.parent().ok_or(OutputError::InvalidTemplate)?),
                stem: path.file_name().ok_or(OutputError::InvalidTemplate)?.into(),
                extension,
            })
        } else {
            // Preserve non-UTF-8 source names for ordinary CLI exports.
            let mut stem = stem.to_owned();
            stem.push(".plims");
            Ok(Self {
                folders,
                stem,
                extension,
            })
        }
    }

    pub fn candidates(&self) -> impl Iterator<Item = OsString> {
        (0..100).map(|n| {
            let mut name = self.stem.clone();
            if n > 0 {
                name.push(format!("-{n}"));
            }
            name.push(".");
            name.push(self.extension);
            name
        })
    }
}

impl Destination {
    /// Keep a discovered subtree under the selected output root. Publication
    /// opens these components with the same no-follow walk as template folders.
    pub fn preserving(self, relative: &str) -> Result<Self, OutputError> {
        if relative.is_empty() {
            return Ok(self);
        }
        if relative.split('/').count() > 64
            || relative
                .split('/')
                .any(|part| matches!(part, "" | "." | "..") || part.contains(['\\', ':', '\0']))
        {
            return Err(OutputError::InvalidDestination);
        }
        let (directory, stem) = match self {
            Self::Directory(dir) => (dir, None),
            Self::Named {
                directory: Some(dir),
                template,
            } => (dir, template.stem),
            _ => return Err(OutputError::InvalidDestination),
        };
        Ok(Self::Named {
            directory: Some(directory),
            template: NameTemplate {
                stem,
                folders: relative.into(),
            },
        })
    }

    pub fn configured(
        directory: Option<PathBuf>,
        template: Option<&str>,
    ) -> Result<Self, OutputError> {
        if let Some(path) = &directory
            && !local_path(path)
        {
            return Err(OutputError::InvalidDestination);
        }
        match template {
            None => Ok(directory.map_or(Self::Sibling, Self::Directory)),
            Some(text) => Ok(Self::Named {
                directory,
                template: NameTemplate::parse(text)?,
            }),
        }
    }

    pub(super) fn root<'a>(&'a self, source: &'a Path) -> Result<&'a Path, OutputError> {
        match self {
            Self::Sibling
            | Self::Named {
                directory: None, ..
            } => source.parent().ok_or(OutputError::InvalidDestination),
            Self::Directory(dir)
            | Self::Named {
                directory: Some(dir),
                ..
            } if local_path(dir) => Ok(dir),
            _ => Err(OutputError::InvalidDestination),
        }
    }

    pub(super) fn template(&self) -> Option<&NameTemplate> {
        if let Self::Named { template, .. } = self {
            Some(template)
        } else {
            None
        }
    }

    /// Filename-only examples with no directory never touch the filesystem.
    /// A preview for an actual destination is advisory; it reserves nothing.
    pub fn preview(
        &self,
        source: &Path,
        format: Format,
        width: u32,
        height: u32,
    ) -> Result<PathBuf, OutputError> {
        self.preview_avoiding(source, format, width, height, &HashSet::new())
    }

    pub fn preview_avoiding(
        &self,
        source: &Path,
        format: Format,
        width: u32,
        height: u32,
        planned: &HashSet<PathBuf>,
    ) -> Result<PathBuf, OutputError> {
        let extension = match format {
            Format::Mp4 => "mp4",
            Format::Mov => "mov",
            _ => {
                codec(format)
                    .filter(|c| c.write)
                    .ok_or(OutputError::InvalidDestination)?
                    .extension
            }
        };
        let name = Name::expand(source, self.template(), width, height, extension)?;
        let root = self.root(source)?;
        let directory = root.join(&name.folders);
        let mut candidates = name
            .candidates()
            .filter(|file| !planned.contains(&directory.join(file)));
        if root.as_os_str().is_empty() {
            return Ok(directory.join(candidates.next().ok_or(OutputError::Conflict)?));
        }
        #[cfg(unix)]
        {
            use rustix::fs::{AtFlags, statat};
            use rustix::io::Errno;
            let canonical = root
                .canonicalize()
                .map_err(|_| OutputError::InvalidDestination)?;
            let root = unix::open_root(&canonical)?;
            let Some(folder) = unix::descend(&root, &name.folders, false)? else {
                return Ok(directory.join(candidates.next().ok_or(OutputError::Conflict)?));
            };
            for candidate in candidates {
                match statat(&folder, &candidate, AtFlags::SYMLINK_NOFOLLOW) {
                    Err(Errno::NOENT) => return Ok(directory.join(candidate)),
                    Ok(_) => continue,
                    Err(_) => return Err(OutputError::InvalidDestination),
                }
            }
        }
        #[cfg(not(unix))]
        {
            if !name.folders.as_os_str().is_empty() || !root.is_dir() {
                return Err(OutputError::InvalidDestination);
            }
            for candidate in candidates {
                let path = directory.join(candidate);
                if path
                    .symlink_metadata()
                    .is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound)
                {
                    return Ok(path);
                }
            }
        }
        Err(OutputError::Conflict)
    }
}

#[cfg(unix)]
pub(super) mod unix {
    use super::*;
    use rustix::fd::OwnedFd;
    use rustix::fs::{Mode, OFlags, mkdirat, open, openat};
    use rustix::io::Errno;

    const FLAGS: OFlags = OFlags::RDONLY
        .union(OFlags::CLOEXEC)
        .union(OFlags::DIRECTORY)
        .union(OFlags::NOFOLLOW);

    pub fn open_root(root: &Path) -> Result<OwnedFd, OutputError> {
        open(root, FLAGS, Mode::empty()).map_err(|_| OutputError::InvalidDestination)
    }

    pub fn check_location(fd: &OwnedFd, path: &Path) -> Result<(), OutputError> {
        use rustix::fs::{fstat, lstat};
        let handle = fstat(fd).map_err(|_| OutputError::InvalidDestination)?;
        let entry = lstat(path).map_err(|_| OutputError::InvalidDestination)?;
        if (handle.st_dev, handle.st_ino) != (entry.st_dev, entry.st_ino) {
            return Err(OutputError::InvalidDestination);
        }
        Ok(())
    }

    /// Resolve exactly one component per descriptor. Never follow a symlink,
    /// including one created between mkdirat and the subsequent openat.
    pub fn descend(
        root: &OwnedFd,
        folders: &Path,
        create: bool,
    ) -> Result<Option<OwnedFd>, OutputError> {
        let mut parent = root.try_clone().map_err(|_| OutputError::Write)?;
        for component in folders {
            if create {
                match mkdirat(&parent, component, Mode::RWXU) {
                    Ok(()) | Err(Errno::EXIST) => (),
                    Err(error) => return Err(OutputError::from_write(&error.into())),
                }
            }
            parent = match openat(&parent, component, FLAGS, Mode::empty()) {
                Ok(fd) => fd,
                Err(Errno::NOENT) if !create => return Ok(None),
                Err(_) => return Err(OutputError::InvalidDestination),
            };
        }
        Ok(Some(parent))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn date_tokens_follow_the_utc_gregorian_calendar() {
        assert_eq!(year_month(0), Some((1970, 1)));
        assert_eq!(year_month(10_957 + 59), Some((2000, 2)));
        assert_eq!(year_month(10_957 + 60), Some((2000, 3)));
        assert_eq!(year_month(47_482 + 59), Some((2100, 3)));
        assert_eq!(year_month(u64::MAX), None);
    }

    #[test]
    fn template_validation_is_bounded_and_inserts_names_literally() {
        for template in [
            "",
            "/{name}.{ext}",
            "a/../{name}.{ext}",
            "a//b.{ext}",
            "./{name}.{ext}",
            "a/b/c/d/e.{ext}",
            "C:\\bad.{ext}",
            "http://test.{ext}",
            "test\0.{ext}",
            "x/{unknown}.{ext}",
            "{name}.png",
            "{ext}.{ext}",
            ".{ext}",
            "{name}.{ext}.sh",
        ] {
            assert_eq!(
                NameTemplate::parse(template),
                Err(OutputError::InvalidTemplate),
                "{template:?}"
            );
        }
        let dest = Destination::configured(None, Some("{name}-{width}x{height}.{ext}")).unwrap();
        assert_eq!(
            dest.preview(Path::new("雪 {height}.png"), Format::Jpeg, 24, 48)
                .unwrap(),
            Path::new("雪 {height}-24x48.jpg")
        );
        let dest = Destination::configured(None, Some("{name}/example.{ext}")).unwrap();
        assert_eq!(
            dest.preview(Path::new("...png"), Format::Webp, 1, 1),
            Err(OutputError::InvalidTemplate)
        );
    }
}
