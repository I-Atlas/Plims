mod naming;

use naming::Name;
pub use naming::NameTemplate;
use std::fs;
use std::io::{self, Write};
use std::path::{Path, PathBuf};

use plims_media::{DecodeLimits, Image, ImageInfo, MediaError, WebpImage, decode_file};
use tempfile::{Builder, NamedTempFile};
use thiserror::Error;

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub enum Destination {
    #[default]
    Sibling,
    Directory(PathBuf),
    Named {
        directory: Option<PathBuf>,
        template: NameTemplate,
    },
}

#[derive(Clone, Copy, Debug, Eq, Error, PartialEq)]
pub enum OutputError {
    #[error("select a writable local directory, in-place output is prohibited")]
    InvalidDestination,
    #[error("use a relative name template ending in .{{ext}}")]
    InvalidTemplate,
    #[error("could not write to private storage or the selected directory")]
    Write,
    #[error("not enough space to save this file")]
    StorageFull,
    #[error("cannot reach the target size with these settings")]
    TargetUnreachable,
    #[error("temporary storage limit exceeded")]
    TemporaryLimit,
    #[error("could not verify the encoded image against the requested output")]
    Verification,
    #[error("select a destination with fewer name collisions")]
    Conflict,
    #[error("video processing failed ({0})")]
    Video(&'static str),
    #[error(transparent)]
    Media(#[from] MediaError),
}

impl OutputError {
    fn from_write(error: &io::Error) -> Self {
        match error.kind() {
            io::ErrorKind::StorageFull | io::ErrorKind::QuotaExceeded => Self::StorageFull,
            _ => Self::Write,
        }
    }

    pub fn code(self) -> &'static str {
        match self {
            Self::InvalidDestination => "invalid_destination",
            Self::InvalidTemplate => "invalid_template",
            Self::Write => "write_failed",
            Self::StorageFull => "storage_full",
            Self::TargetUnreachable => "target_unreachable",
            Self::TemporaryLimit => "temporary_limit",
            Self::Verification => "verification_failed",
            Self::Conflict => "output_conflict",
            Self::Media(error) => error.code(),
            Self::Video(code) => code,
        }
    }
}

pub(crate) enum Candidate {
    Png(Image),
    Webp(WebpImage),
    Export(plims_media::ExportImage),
}

impl Candidate {
    fn verify(
        &self,
        file: fs::File,
        mut limits: DecodeLimits,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<ImageInfo, OutputError> {
        let result = match self {
            Self::Png(image) => {
                limits.memory = limits.memory.saturating_sub(image.pixel_bytes());
                decode_file(file, limits, check).and_then(|candidate| {
                    if candidate.info.media_type == "image/png" && candidate.same_pixels(image) {
                        Ok(candidate.info)
                    } else {
                        Err(MediaError::Corrupt)
                    }
                })
            }
            Self::Export(image) => image.verify(file, limits, check),
            Self::Webp(image) => image.verify(file, limits, check),
        };
        result.map_err(|error| match error {
            MediaError::Corrupt | MediaError::Unsupported => OutputError::Verification,
            other => OutputError::Media(other),
        })
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, serde::Serialize)]
#[serde(tag = "kind", content = "bytes", rename_all = "snake_case")]
pub enum SizeChange {
    Saved(u64),
    Unchanged,
    Increased(u64),
}

impl SizeChange {
    pub fn measure(input: u64, output: u64) -> Self {
        match input.cmp(&output) {
            std::cmp::Ordering::Less => Self::Increased(output - input),
            std::cmp::Ordering::Equal => Self::Unchanged,
            std::cmp::Ordering::Greater => Self::Saved(input - output),
        }
    }
}

// A scoped fault on one worker lets tests exercise a full volume without
// touching machine-wide quotas or consuming actual free space.
#[cfg(test)]
thread_local! {
    pub(crate) static FAIL_NEXT_WRITE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

struct LimitedWriter<'a> {
    file: &'a mut NamedTempFile,
    remaining: u64,
    failure: Option<OutputError>,
}

impl Write for LimitedWriter<'_> {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        if data.len() as u64 > self.remaining {
            self.failure = Some(OutputError::TemporaryLimit);
            return Err(io::Error::other("temporary storage limit"));
        }
        #[cfg(test)]
        let result = if FAIL_NEXT_WRITE.replace(false) {
            Err(io::Error::from(io::ErrorKind::StorageFull))
        } else {
            self.file.write(data)
        };
        #[cfg(not(test))]
        let result = self.file.write(data);
        let written = result.inspect_err(|error| {
            self.failure = Some(OutputError::from_write(error));
        })?;
        self.remaining -= written as u64;
        Ok(written)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.file.flush().inspect_err(|error| {
            self.failure = Some(OutputError::from_write(error));
        })
    }
}

struct Verified {
    fingerprint: (u64, std::time::SystemTime),
    name: Name,
}

// Drop the partial before releasing its locked journal entry. The journal lives
// in the caller's private application-state directory, never in the input tree.
pub(crate) struct Stage {
    file: NamedTempFile,
    #[cfg(unix)]
    journal: NamedTempFile,
    #[cfg(unix)]
    root: rustix::fd::OwnedFd,
    source: PathBuf,
    directory: PathBuf,
    template: Option<NameTemplate>,
    verified: Option<Verified>,
}

#[cfg(unix)]
fn owns_path(file: &NamedTempFile) -> bool {
    use std::os::unix::fs::MetadataExt;
    let Ok(handle) = file.as_file().metadata() else {
        return false;
    };
    let Ok(entry) = file.path().symlink_metadata() else {
        return false;
    };
    entry.is_file() && handle.dev() == entry.dev() && handle.ino() == entry.ino()
}

#[cfg(unix)]
impl Drop for Stage {
    fn drop(&mut self) {
        // tempfile normally unlinks by name. Never unlink an observed replacement.
        if !owns_path(&self.file) {
            self.file.disable_cleanup(true);
        }
        if !owns_path(&self.journal) {
            self.journal.disable_cleanup(true);
        }
    }
}

impl Stage {
    pub(crate) fn create(
        source: &Path,
        destination: &Destination,
        state: &Path,
    ) -> Result<Self, OutputError> {
        let directory = destination.root(source)?;
        let directory = if directory.as_os_str().is_empty() {
            Path::new(".")
        } else {
            directory
        };
        if !directory.is_dir() {
            return Err(OutputError::InvalidDestination);
        }
        let directory = directory.canonicalize().map_err(|_| OutputError::Write)?;
        // Keep the staging volume's directory handle through publication.
        #[cfg(unix)]
        let root = naming::unix::open_root(&directory)?;
        let file = Builder::new()
            .prefix(".plims-")
            .suffix(".part")
            .tempfile_in(&directory)
            .map_err(|error| OutputError::from_write(&error))?;
        #[cfg(unix)]
        let journal = register(&file, state).map_err(|error| OutputError::from_write(&error))?;
        #[cfg(not(unix))]
        let _ = state;
        Ok(Self {
            file,
            #[cfg(unix)]
            journal,
            #[cfg(unix)]
            root,
            source: source.to_owned(),
            directory,
            template: destination.template().cloned(),
            verified: None,
        })
    }

    pub(crate) fn write(
        &mut self,
        image: &Candidate,
        limit: u64,
        check: impl Fn() -> Result<(), MediaError>,
        progress: impl FnMut(u32),
    ) -> Result<u64, OutputError> {
        self.verified = None;
        let mut writer = LimitedWriter {
            file: &mut self.file,
            remaining: limit,
            failure: None,
        };
        let result = match image {
            Candidate::Png(png) => png.encode(&mut writer, check, progress),
            Candidate::Export(export) => export.encode(&mut writer, check, progress),
            Candidate::Webp(webp) => webp.encode(&mut writer, check),
        };
        // Preserve the actual storage failure even if the encoder wraps
        // all writer errors as a generic codec failure.
        if let Some(error) = writer.failure {
            return Err(error);
        }
        result?;
        writer
            .file
            .as_file()
            .sync_all()
            .map_err(|error| OutputError::from_write(&error))?;
        Ok(limit - writer.remaining)
    }

    fn fingerprint(&self) -> Result<(u64, std::time::SystemTime), OutputError> {
        #[cfg(unix)]
        if !owns_path(&self.file) {
            return Err(OutputError::Verification);
        }
        let metadata = self
            .file
            .as_file()
            .metadata()
            .map_err(|_| OutputError::Verification)?;
        Ok((
            metadata.len(),
            metadata.modified().map_err(|_| OutputError::Verification)?,
        ))
    }

    pub(crate) fn verify(
        &mut self,
        image: &Candidate,
        mut limits: DecodeLimits,
        bytes: u64,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<ImageInfo, OutputError> {
        limits.input_bytes = bytes;
        self.verified = None;
        let before = self.fingerprint()?;
        if before.0 != bytes {
            return Err(OutputError::Verification);
        }
        let file = self.file.reopen().map_err(|_| OutputError::Verification)?;
        let info = image.verify(file, limits, check)?;
        if info.bytes != bytes || before != self.fingerprint()? {
            return Err(OutputError::Verification);
        }
        let extension = crate::images::by_type(info.media_type)
            .filter(|codec| codec.write)
            .ok_or(OutputError::Verification)?
            .extension;
        self.verified = Some(Verified {
            fingerprint: before,
            name: Name::expand(
                &self.source,
                self.template.as_ref(),
                info.width,
                info.height,
                extension,
            )?,
        });
        Ok(info)
    }

    /// Import the privately encoded and reopened movie into the same
    /// ownership journal and exclusive publication path as an image.
    pub(crate) fn stage_video(
        &mut self,
        candidate: &Path,
        info: ImageInfo,
        check: impl Fn() -> Result<(), OutputError>,
    ) -> Result<(), OutputError> {
        use std::io::Read;
        let mut file = plims_media::open_input(candidate)?;
        let original = file.metadata().map_err(|_| OutputError::Verification)?;
        if original.len() != info.bytes || info.bytes == 0 {
            return Err(OutputError::Verification);
        }
        let mut buffer = vec![0; 512 * 1024];
        let mut remaining = info.bytes;
        while remaining != 0 {
            check()?;
            let n = remaining.min(buffer.len() as u64) as usize;
            file.read_exact(&mut buffer[..n])
                .map_err(|_| OutputError::Verification)?;
            self.file
                .write_all(&buffer[..n])
                .map_err(|e| OutputError::from_write(&e))?;
            remaining -= n as u64;
        }
        self.file
            .as_file()
            .sync_all()
            .map_err(|e| OutputError::from_write(&e))?;
        let after = file.metadata().map_err(|_| OutputError::Verification)?;
        let fingerprint = self.fingerprint()?;
        if after.len() != original.len()
            || original.modified().ok() != after.modified().ok()
            || fingerprint.0 != info.bytes
        {
            return Err(OutputError::Verification);
        }
        let extension = match info.media_type {
            "video/mp4" => "mp4",
            "video/quicktime" => "mov",
            _ => return Err(OutputError::Verification),
        };
        self.verified = Some(Verified {
            fingerprint,
            name: Name::expand(
                &self.source,
                self.template.as_ref(),
                info.width,
                info.height,
                extension,
            )?,
        });
        Ok(())
    }

    pub(crate) fn commit(&self, automatic: bool) -> Result<PathBuf, OutputError> {
        let verified = self.verified.as_ref().ok_or(OutputError::Verification)?;
        let name = &verified.name;
        let directory = self.directory.join(&name.folders);
        if verified.fingerprint != self.fingerprint()? {
            return Err(OutputError::Verification);
        }
        #[cfg(unix)]
        let parent = {
            naming::unix::check_location(&self.root, &self.directory)?;
            naming::unix::descend(&self.root, &name.folders, true)?
                .ok_or(OutputError::InvalidDestination)?
        };
        #[cfg(not(unix))]
        if !name.folders.as_os_str().is_empty() {
            return Err(OutputError::InvalidDestination);
        }
        // A hard link claims the final name atomically, on this volume only.
        // Dropping the private name afterwards cannot remove the public link.
        #[cfg(target_os = "macos")]
        if !crate::discovery::mark_generated(self.file.as_file())
            && automatic
            && self.template.is_some()
        {
            // A custom name lacks the standard .plims suffix. Without the
            // marker the export could become its own next automatic input.
            return Err(OutputError::Write);
        }
        #[cfg(not(target_os = "macos"))]
        let _ = automatic;
        for candidate in name.candidates() {
            if verified.fingerprint != self.fingerprint()? {
                return Err(OutputError::Verification);
            }
            #[cfg(unix)]
            let result = {
                use rustix::fs::{AtFlags, linkat};
                let staged = self
                    .file
                    .path()
                    .file_name()
                    .ok_or(OutputError::Verification)?;
                naming::unix::check_location(&parent, &directory)?;
                linkat(&self.root, staged, &parent, &candidate, AtFlags::empty())
                    .map_err(io::Error::from)
            };
            #[cfg(not(unix))]
            let result = fs::hard_link(self.file.path(), directory.join(&candidate));
            match result {
                Ok(()) => return Ok(directory.join(&candidate)),
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(error) => return Err(OutputError::from_write(&error)),
            }
        }
        Err(OutputError::Conflict)
    }
}

#[cfg(unix)]
fn register(file: &NamedTempFile, state: &Path) -> io::Result<NamedTempFile> {
    use std::os::unix::ffi::OsStrExt;
    use std::os::unix::fs::MetadataExt;

    let mut entry = Builder::new()
        .prefix("stage-")
        .suffix(".owner")
        .tempfile_in(state)?;
    entry.as_file().lock()?;
    let metadata = file.as_file().metadata()?;
    entry.write_all(b"PLIMS1\0")?;
    entry.write_all(&metadata.dev().to_le_bytes())?;
    entry.write_all(&metadata.ino().to_le_bytes())?;
    entry.write_all(file.path().as_os_str().as_bytes())?;
    entry.as_file().sync_all()?;
    Ok(entry)
}

/// Recover only recorded, unlocked objects in a private application journal.
/// Leave anything uncertain, including platforms without an identity check.
#[cfg(unix)]
pub fn recover(state: &Path) -> io::Result<usize> {
    use std::ffi::OsStr;
    use std::io::Read;
    use std::os::unix::ffi::OsStrExt;
    use std::os::unix::fs::MetadataExt;

    let mut recovered = 0;
    for entry in fs::read_dir(state)? {
        let entry = entry?;
        let name = entry.file_name();
        let name = name.to_string_lossy();
        if !name.starts_with("stage-") || !name.ends_with(".owner") || !entry.file_type()?.is_file()
        {
            continue;
        }
        let Ok(file) = fs::File::open(entry.path()) else {
            continue;
        };
        if file.try_lock().is_err() {
            continue;
        }
        let mut record = Vec::new();
        if (&file).take(8193).read_to_end(&mut record).is_err()
            || !(24..=8192).contains(&record.len())
            || !record.starts_with(b"PLIMS1\0")
        {
            continue;
        }
        let path = Path::new(OsStr::from_bytes(&record[23..]));
        let Some(name) = path.file_name().and_then(OsStr::to_str) else {
            continue;
        };
        if !path.is_absolute() || !name.starts_with(".plims-") || !name.ends_with(".part") {
            continue;
        }
        let Ok(metadata) = path.symlink_metadata() else {
            continue;
        };
        if metadata.is_file()
            && metadata.dev().to_le_bytes() == record[7..15]
            && metadata.ino().to_le_bytes() == record[15..23]
            && fs::remove_file(path).is_ok()
        {
            fs::remove_file(entry.path())?;
            recovered += 1;
        }
    }
    Ok(recovered)
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    #[test]
    fn only_reap_a_proven_inactive_stage() {
        let state = tempfile::tempdir().unwrap();
        let out = tempfile::tempdir().unwrap();
        let source = out.path().join("photo.png");
        let stage = || Stage::create(&source, &Destination::Sibling, state.path()).unwrap();
        let live = stage();
        let abandoned = Builder::new()
            .prefix(".plims-")
            .suffix(".part")
            .tempfile_in(out.path())
            .unwrap();
        let entry = register(&abandoned, state.path()).unwrap();
        let (_, path) = abandoned.keep().unwrap();
        drop(entry.keep().unwrap());
        let unknown = out.path().join(".plims-any.part");
        fs::write(&unknown, b"private").unwrap();
        assert_eq!(recover(state.path()).unwrap(), 1);
        assert!(live.file.path().exists());
        assert!(!path.exists());
        assert_eq!(fs::read(unknown).unwrap(), b"private");
    }
}

#[cfg(test)]
mod verification_tests {
    use super::*;
    use image::{ExtendedColorType, codecs::webp::WebPEncoder};

    #[test]
    fn valid_files_of_the_wrong_type_geometry_or_alpha_cannot_commit() {
        let state = tempfile::tempdir().unwrap();
        let out = tempfile::tempdir().unwrap();
        let source = out.path().join("photo.png");
        let png = include_bytes!("../../../specs/fixtures/corners.png");
        let pixels = include_bytes!("../../../specs/fixtures/corners.rgba");
        fs::write(&source, png).unwrap();
        let limits = DecodeLimits::default();
        let check = || Ok(());
        let image = plims_media::decode(&source, limits, check).unwrap();
        let expected = Candidate::Webp(image.into_webp(1920, 1920, limits, check).unwrap());
        let encode = |width, height, samples: &[u8]| {
            let mut bytes = Vec::new();
            WebPEncoder::new_lossless(&mut bytes)
                .encode(samples, width, height, ExtendedColorType::Rgba8)
                .unwrap();
            bytes
        };
        let mut opaque = *pixels;
        for pixel in opaque.as_chunks_mut::<4>().0 {
            pixel[3] = 255;
        }
        // Pass the actual size of each replacement to exercise decode and
        // comparison independently of changes in the length of the file.
        for bytes in [png.to_vec(), encode(2, 3, pixels), encode(3, 2, &opaque)] {
            let mut stage = Stage::create(&source, &Destination::Sibling, state.path()).unwrap();
            stage.file.write_all(&bytes).unwrap();
            stage.file.flush().unwrap();
            assert_eq!(
                stage.verify(&expected, limits, bytes.len() as u64, check),
                Err(OutputError::Verification)
            );
            assert_eq!(stage.commit(false), Err(OutputError::Verification));
        }
        assert_eq!(fs::read(source).unwrap(), png);
        assert_eq!(fs::read_dir(out.path()).unwrap().count(), 1);
        assert_eq!(fs::read_dir(state.path()).unwrap().count(), 0);
    }
}
