//! Typed video requests. The bundled Mac adapter receives local paths and
//! values only. It never chooses a public name or writes to the original.
use crate::catalog::{Format, RecipeError};
use crate::fit::SizeLimit;
use crate::output::OutputError;
use crate::{ImageInfo, MediaError};
use serde::{Deserialize, Serialize};
use std::io::Read;
use std::path::Path;
use std::time::{Duration, Instant};

const MAX_INPUT: u64 = 32 * 1024 * 1024 * 1024;
const MAX_OUTPUT: u64 = 8 * 1024 * 1024 * 1024;
// All passes share the same job deadline, cancellation and private output.
const FIT_ATTEMPTS: u8 = 6;
pub(crate) const TIMEOUT: Duration = Duration::from_secs(2 * 60 * 60);
const UNAVAILABLE: OutputError = OutputError::Video("video_unavailable");

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum VideoEncoding {
    H264,
    Hevc,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AudioMode {
    Keep,
    Aac,
    Remove,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Acceleration {
    Auto,
    Hardware,
    Software,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct VideoExport {
    pub container: Format,
    pub codec: VideoEncoding,
    pub quality: u8,
    pub bitrate: Option<u32>,
    pub long_edge: Option<u32>,
    pub fps: Option<u32>,
    pub audio: AudioMode,
    pub acceleration: Acceleration,
    pub optimize: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fit: Option<SizeLimit>,
}

impl VideoExport {
    pub(crate) fn validate(self) -> Result<(), RecipeError> {
        if !matches!(self.container, Format::Mp4 | Format::Mov)
            || !(1..=100).contains(&self.quality)
            || self
                .bitrate
                .is_some_and(|b| !(64_000..=200_000_000).contains(&b))
            || self.long_edge.is_some_and(|v| !(16..=4096).contains(&v))
            || self.fps.is_some_and(|v| !(1..=240).contains(&v))
            || self.fit.is_some_and(|limit| limit.bytes == 0)
        {
            return Err(RecipeError::InvalidExport);
        }
        Ok(())
    }

    pub(crate) fn filename(self) -> &'static str {
        if self.container == Format::Mov {
            "movie.mov"
        } else {
            "movie.mp4"
        }
    }
}

#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoInfo {
    pub width: u32,
    pub height: u32,
    pub duration_ms: u64,
    pub rotation: i32,
    pub fps: f64,
    pub variable: bool,
    pub hdr: bool,
    pub codec: String,
    pub audio: Option<String>,
    pub color: Option<String>,
}

impl VideoInfo {
    fn dimensions(&self, media_type: &'static str, bytes: u64) -> ImageInfo {
        ImageInfo {
            media_type,
            width: self.width,
            height: self.height,
            bytes,
            transparent: false,
        }
    }
}

#[derive(Clone, Debug, Deserialize)]
pub struct VideoResult {
    pub input: VideoInfo,
    pub output: Option<VideoInfo>,
    pub encoder: Option<String>,
    pub width: u32,
    pub height: u32,
}

pub(crate) enum Update {
    Progress(u32),
    Verifying,
}

#[derive(Serialize)]
struct Request<'a> {
    source: &'a Path,
    output: Option<&'a Path>,
    options: VideoExport,
    attempts: u8,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum Reply {
    Progress { progress: u32 },
    Verifying { verifying: bool },
    Error { error: String },
    Done(Box<VideoResult>),
}

// Never forward arbitrary diagnostics from the subprocess.
fn failure(code: &str) -> OutputError {
    if code == "target_unreachable" {
        return OutputError::TargetUnreachable;
    }
    let code = [
        "unsupported_media",
        "corrupt_media",
        "unsupported_streams",
        "hdr_unsupported",
        "incompatible_audio",
        "invalid_video_options",
        "video_limit",
        "hardware_unavailable",
        "software_unavailable",
        "encoder_unavailable",
        "encode_failed",
        "verification_failed",
        "write_failed",
        "storage_full",
        "read_failed",
        "invalid_input",
        "unsupported_color",
    ]
    .into_iter()
    .find(|c| *c == code)
    .unwrap_or("encode_failed");
    OutputError::Video(code)
}

struct Source {
    file: std::fs::File,
    bytes: u64,
    media_type: &'static str,
}

fn open(path: &Path) -> Result<Source, OutputError> {
    if !path.is_absolute() {
        return Err(MediaError::InvalidInput.into());
    }
    let mut file = plims_media::open_input(path)?;
    let meta = file.metadata().map_err(|_| MediaError::Read)?;
    if !meta.is_file() || meta.len() > MAX_INPUT {
        return Err(MediaError::InputLimit.into());
    }
    let mut header = [0; 12];
    file.read_exact(&mut header)
        .map_err(|_| MediaError::Corrupt)?;
    let media_type = match &header[4..8] {
        b"ftyp" if &header[8..] != b"qt  " => "video/mp4",
        b"ftyp" | b"moov" | b"mdat" | b"wide" | b"free" => "video/quicktime",
        _ => return Err(MediaError::Unsupported.into()),
    };
    Ok(Source {
        file,
        bytes: meta.len(),
        media_type,
    })
}

pub fn preview(source: &Path, options: VideoExport) -> Result<VideoResult, OutputError> {
    options
        .validate()
        .map_err(|_| failure("invalid_video_options"))?;
    open(source)?;
    let start = Instant::now();
    run(
        Request {
            source,
            output: None,
            options,
            attempts: 0,
        },
        || {
            if start.elapsed() >= Duration::from_secs(15) {
                Err(MediaError::Timeout.into())
            } else {
                Ok(())
            }
        },
        |_| {},
    )
}

pub(crate) fn encode(
    source: &Path,
    output: &Path,
    options: VideoExport,
    check: impl Fn() -> Result<(), OutputError>,
    update: impl FnMut(Update),
) -> Result<(ImageInfo, ImageInfo, VideoResult), OutputError> {
    let input = open(source)?;
    let before = input.file.metadata().map_err(|_| MediaError::Read)?;
    let result = run(
        Request {
            source,
            output: Some(output),
            options,
            attempts: if options.fit.is_some() {
                FIT_ATTEMPTS
            } else {
                1
            },
        },
        check,
        update,
    )?;
    let after = source.symlink_metadata().map_err(|_| MediaError::Read)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if before.dev() != after.dev() || before.ino() != after.ino() {
            return Err(MediaError::Read.into());
        }
    }
    if before.len() != after.len() || before.modified().ok() != after.modified().ok() {
        return Err(MediaError::Read.into());
    }
    let movie = open(output).map_err(|_| OutputError::Verification)?;
    let info = result.output.as_ref().ok_or(OutputError::Verification)?;
    let codec = match options.codec {
        VideoEncoding::H264 => "h264",
        VideoEncoding::Hevc => "hevc",
    };
    let expected_audio = options.audio != AudioMode::Remove && result.input.audio.is_some();
    let expected_type = if options.container == Format::Mov {
        "video/quicktime"
    } else {
        "video/mp4"
    };
    if movie.bytes > MAX_OUTPUT {
        return Err(OutputError::TemporaryLimit);
    }
    // Measure the closed container ourselves. The same byte count is checked
    // against the staged file and its fingerprint at publication.
    if let Some(limit) = options.fit {
        limit.check(movie.bytes)?;
    }
    if result.encoder.as_deref().is_none_or(str::is_empty)
        || info.codec != codec
        || info.hdr
        || result.input.hdr
        || info.width == 0
        || info.height == 0
        || info.duration_ms == 0
        || (info.width, info.height) != (result.width, result.height)
        || info.audio.is_some() != expected_audio
        || movie.media_type != expected_type
    {
        return Err(OutputError::Verification);
    }
    Ok((
        result.input.dimensions(input.media_type, input.bytes),
        info.dimensions(movie.media_type, movie.bytes),
        result,
    ))
}

#[cfg(not(all(target_os = "macos", target_arch = "aarch64")))]
fn run(
    _: Request<'_>,
    _: impl Fn() -> Result<(), OutputError>,
    _: impl FnMut(Update),
) -> Result<VideoResult, OutputError> {
    Err(UNAVAILABLE)
}

#[cfg(all(target_os = "macos", target_arch = "aarch64"))]
fn run(
    request: Request<'_>,
    check: impl Fn() -> Result<(), OutputError>,
    mut update: impl FnMut(Update),
) -> Result<VideoResult, OutputError> {
    use rustix::fs::{OFlags, fcntl_setfl};
    use std::io::{ErrorKind, Write};
    use std::process::{Command, Stdio};

    check()?;
    // Resolve only the embedded, signed sibling. Never search PATH, a source
    // folder or a configurable application for an encoder.
    let helper = std::env::current_exe()
        .map_err(|_| UNAVAILABLE)?
        .with_file_name("PlimsVideo");
    if !helper.symlink_metadata().is_ok_and(|m| m.is_file()) {
        return Err(UNAVAILABLE);
    }
    let mut child = Command::new(helper)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| UNAVAILABLE)?;
    let answer = (|| {
        let mut stdin = child.stdin.take().ok_or(UNAVAILABLE)?;
        serde_json::to_writer(&mut stdin, &request).map_err(|_| UNAVAILABLE)?;
        stdin.write_all(b"\n").map_err(|_| UNAVAILABLE)?;
        drop(stdin);
        let mut pipe = child.stdout.take().ok_or(UNAVAILABLE)?;
        fcntl_setfl(&pipe, OFlags::NONBLOCK).map_err(|_| UNAVAILABLE)?;
        let mut pending = Vec::new();
        let mut total = 0;
        let mut buffer = [0_u8; 4096];
        let mut answer = None;
        let mut closed = false;
        loop {
            check()?;
            if let Some(output) = request.output
                && output
                    .symlink_metadata()
                    .is_ok_and(|m| m.len() > MAX_OUTPUT)
            {
                return Err(OutputError::TemporaryLimit);
            }
            if !closed {
                match pipe.read(&mut buffer) {
                    Ok(0) => closed = true,
                    Ok(n) => {
                        total += n;
                        if total > 64 * 1024 {
                            return Err(OutputError::Verification);
                        }
                        pending.extend_from_slice(&buffer[..n]);
                        while let Some(end) = pending.iter().position(|c| *c == b'\n') {
                            let line: Vec<_> = pending.drain(..=end).collect();
                            if answer.is_some() {
                                return Err(OutputError::Verification);
                            }
                            match serde_json::from_slice(&line)
                                .map_err(|_| OutputError::Verification)?
                            {
                                Reply::Progress { progress } => {
                                    update(Update::Progress(progress.min(100)))
                                }
                                Reply::Verifying { verifying: true } => update(Update::Verifying),
                                Reply::Verifying { verifying: false } => {
                                    return Err(OutputError::Verification);
                                }
                                Reply::Error { error } => return Err(failure(&error)),
                                Reply::Done(result) => answer = Some(*result),
                            }
                        }
                        continue;
                    }
                    Err(e) if e.kind() == ErrorKind::WouldBlock => {}
                    Err(_) => return Err(UNAVAILABLE),
                }
            }
            if closed && let Some(status) = child.try_wait().map_err(|_| UNAVAILABLE)? {
                if !status.success() || !pending.is_empty() {
                    return Err(failure("encode_failed"));
                }
                return answer.ok_or(OutputError::Verification);
            }
            std::thread::sleep(Duration::from_millis(25));
        }
    })();
    if answer.is_err() {
        let _ = child.kill();
        let _ = child.wait();
    }
    answer
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::catalog::{Catalog, Selection};
    use crate::output::{Destination, Stage};

    fn request() -> VideoExport {
        VideoExport {
            container: Format::Mp4,
            codec: VideoEncoding::H264,
            quality: 75,
            bitrate: None,
            long_edge: None,
            fps: None,
            audio: AudioMode::Keep,
            acceleration: Acceleration::Auto,
            optimize: false,
            fit: None,
        }
    }

    #[test]
    fn only_typed_bounded_options_compile() {
        let options = request();
        let selection = Selection::Id("video-export");
        let catalog = Catalog::video_export(options);
        let plan = catalog.resolve(selection).unwrap();
        assert_eq!(plan.inputs, [Format::Mp4, Format::Mov]);
        let mut json = serde_json::to_value(options).unwrap();
        json["flags"] = "-i file.mov".into();
        assert!(serde_json::from_value::<VideoExport>(json).is_err());
        for invalid in [
            VideoExport {
                container: Format::Webp,
                ..options
            },
            VideoExport {
                fps: Some(0),
                ..options
            },
            VideoExport {
                bitrate: Some(63_999),
                ..options
            },
            VideoExport {
                quality: 101,
                ..options
            },
            VideoExport {
                long_edge: Some(4097),
                ..options
            },
            VideoExport {
                fit: Some(SizeLimit {
                    bytes: 0,
                    allow_resize: true,
                }),
                ..options
            },
        ] {
            assert_eq!(
                Catalog::video_export(invalid).resolve(selection),
                Err(RecipeError::InvalidExport)
            );
        }
    }

    #[test]
    fn fit_is_optional_and_reaches_the_private_movie_request() {
        let mut options = request();
        let old = serde_json::to_value(options).unwrap();
        assert!(old.get("fit").is_none());
        assert_eq!(serde_json::from_value::<VideoExport>(old).unwrap(), options);
        options.fit = Some(SizeLimit {
            bytes: 10_000_000,
            allow_resize: false,
        });
        assert!(options.validate().is_ok());
        let payload = serde_json::to_value(Request {
            source: Path::new("/fixture.mov"),
            output: Some(Path::new("/private/movie.mp4")),
            options,
            attempts: FIT_ATTEMPTS,
        })
        .unwrap();
        assert_eq!(payload["options"]["fit"]["bytes"], 10_000_000);
        assert_eq!(payload["options"]["fit"]["allowResize"], false);
        assert_eq!(payload["attempts"], FIT_ATTEMPTS);
        assert_eq!(
            failure("target_unreachable"),
            OutputError::TargetUnreachable
        );
    }

    #[test]
    fn reject_playlists_wrong_content_and_indirect_inputs_before_launch() {
        let root = tempfile::tempdir().unwrap();
        let source = root.path().join("movie.mp4");
        for input in [
            b"#EXTM3U\nhttps://example.invalid/x".as_slice(),
            b"\x89PNG\r\n\x1a\n\x00\x00\x00\r",
        ] {
            std::fs::write(&source, input).unwrap();
            assert_eq!(
                preview(&source, request()).unwrap_err().code(),
                "unsupported_media"
            );
        }
        for path in [
            "https://example.invalid",
            "relative.mov",
            "//server/file.mp4",
        ] {
            assert_eq!(
                preview(Path::new(path), request()).unwrap_err().code(),
                "invalid_input"
            );
        }
        #[cfg(unix)]
        {
            let alias = root.path().join("alias.mp4");
            std::os::unix::fs::symlink(&source, &alias).unwrap();
            assert_eq!(
                preview(&alias, request()).unwrap_err().code(),
                "invalid_input"
            );
        }
        assert_eq!(failure("private diagnostic").code(), "encode_failed");
    }

    #[test]
    fn staged_movie_uses_verified_dimensions_and_never_replaces_files() {
        let root = tempfile::tempdir().unwrap();
        let state = tempfile::tempdir().unwrap();
        let original = root.path().join("旅行.mov");
        let candidate = root.path().join("candidate.mp4");
        let data = include_bytes!("../../../specs/fixtures/video/silent.mp4");
        std::fs::write(&original, b"source").unwrap();
        std::fs::write(&candidate, data).unwrap();
        let info = ImageInfo {
            media_type: "video/mp4",
            width: 320,
            height: 180,
            bytes: data.len() as u64,
            transparent: false,
        };
        let destination =
            Destination::configured(None, Some("{name}-{width}x{height}.{ext}")).unwrap();
        let taken = root.path().join("旅行-320x180.mp4");
        std::fs::write(&taken, b"other").unwrap();
        {
            let mut stage = Stage::create(&original, &destination, state.path()).unwrap();
            assert_eq!(
                stage.stage_video(&candidate, info, || Err(MediaError::Cancelled.into())),
                Err(OutputError::Media(MediaError::Cancelled))
            );
            assert_eq!(stage.commit(false), Err(OutputError::Verification));
        }
        {
            let mut stage = Stage::create(&original, &destination, state.path()).unwrap();
            stage.stage_video(&candidate, info, || Ok(())).unwrap();
            let saved = stage.commit(false).unwrap();
            assert_eq!(
                saved,
                root.path()
                    .canonicalize()
                    .unwrap()
                    .join("旅行-320x180-1.mp4")
            );
            assert_eq!(std::fs::read(saved).unwrap(), data);
        }
        assert_eq!(std::fs::read(original).unwrap(), b"source");
        assert_eq!(std::fs::read(taken).unwrap(), b"other");
        assert_eq!(state.path().read_dir().unwrap().count(), 0);
    }
}
