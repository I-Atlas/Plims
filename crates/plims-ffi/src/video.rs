use plims_core::catalog::Format;
use plims_core::fit::SizeLimit;
use plims_core::video::{
    Acceleration, AudioMode, VideoEncoding, VideoExport, VideoInfo, VideoResult,
};

#[uniffi::remote(Enum)]
enum VideoEncoding {
    H264,
    Hevc,
}

#[uniffi::remote(Enum)]
enum AudioMode {
    Keep,
    Aac,
    Remove,
}

#[uniffi::remote(Enum)]
enum Acceleration {
    Auto,
    Hardware,
    Software,
}

#[uniffi::remote(Record)]
struct VideoExport {
    container: Format,
    codec: VideoEncoding,
    quality: u8,
    bitrate: Option<u32>,
    long_edge: Option<u32>,
    fps: Option<u32>,
    audio: AudioMode,
    acceleration: Acceleration,
    optimize: bool,
    #[uniffi(default = None)]
    fit: Option<SizeLimit>,
}

#[uniffi::remote(Record)]
struct VideoInfo {
    width: u32,
    height: u32,
    duration_ms: u64,
    rotation: i32,
    fps: f64,
    variable: bool,
    hdr: bool,
    codec: String,
    audio: Option<String>,
    color: Option<String>,
}

#[derive(uniffi::Record)]
pub struct DesktopVideoResult {
    pub input: VideoInfo,
    pub output: Option<VideoInfo>,
    pub encoder: Option<String>,
}

impl From<VideoResult> for DesktopVideoResult {
    fn from(result: VideoResult) -> Self {
        Self {
            input: result.input,
            output: result.output,
            encoder: result.encoder,
        }
    }
}

pub(crate) fn format(media_type: &str) -> Option<Format> {
    match media_type {
        "video/mp4" => Some(Format::Mp4),
        "video/quicktime" => Some(Format::Mov),
        _ => plims_core::images::by_type(media_type).map(|codec| codec.format),
    }
}

/// Resolve display geometry using the same restricted helper as an export.
/// A partial recording has no usable probe yet.
#[uniffi::export]
pub fn probe_video(path: String, options: VideoExport) -> Option<VideoInfo> {
    plims_core::video::preview(path.as_ref(), options)
        .ok()
        .map(|probe| probe.input)
}
