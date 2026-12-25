//! Generate Swift bindings for the core's value types without giving the
//! portable engine a dependency on UniFFI or the Mac runtime.
use plims_core::catalog::{Catalog, Format, Selection};
use plims_core::fit::SizeLimit;
use plims_core::images::{
    Background, ExportOperation, Geometry, IMAGE_CODECS, ImageExport, MetadataPolicy,
};

#[uniffi::remote(Enum)]
enum Format {
    Png,
    Jpeg,
    Webp,
    Mp4,
    Mov,
}

#[uniffi::remote(Enum)]
enum ExportOperation {
    Optimize,
    Convert,
    Resize,
}

#[uniffi::remote(Enum)]
enum Background {
    White,
    Black,
}

#[uniffi::remote(Enum)]
enum Geometry {
    Original,
    Width { pixels: u32 },
    Height { pixels: u32 },
    LongEdge { pixels: u32 },
    Percent { percent: u8 },
    Fit { width: u32, height: u32 },
    Crop { width: u32, height: u32 },
}

#[uniffi::remote(Enum)]
enum MetadataPolicy {
    StripExif,
}

#[uniffi::remote(Record)]
struct SizeLimit {
    bytes: u64,
    allow_resize: bool,
}

#[uniffi::remote(Record)]
struct ImageExport {
    operation: ExportOperation,
    target: Option<Format>,
    geometry: Geometry,
    quality: Option<u8>,
    background: Option<Background>,
    metadata: MetadataPolicy,
    #[uniffi(default = None)]
    fit: Option<SizeLimit>,
    #[uniffi(default = false)]
    adaptive: bool,
}

#[derive(uniffi::Record)]
pub struct DesktopExport {
    pub options: ImageExport,
    pub output_directory: Option<String>,
}

#[derive(uniffi::Record)]
pub struct DesktopCodec {
    pub format: Format,
    pub media_type: String,
    pub file_extension: String,
    pub read: bool,
    pub web_ready_input: bool,
    pub write: bool,
    pub alpha: bool,
    pub lossless: bool,
    pub quality: bool,
    pub animation: bool,
    pub rgb_icc: bool,
}

#[uniffi::export]
pub fn image_capabilities() -> Vec<DesktopCodec> {
    let web_ready = Catalog::builtin().resolve(Selection::Id("web-ready"));
    IMAGE_CODECS
        .iter()
        .map(|codec| DesktopCodec {
            format: codec.format,
            media_type: codec.media_type.into(),
            file_extension: codec.extension.into(),
            read: codec.read,
            web_ready_input: web_ready
                .as_ref()
                .is_ok_and(|plan| plan.inputs.contains(&codec.format)),
            write: codec.write,
            alpha: codec.alpha,
            lossless: codec.lossless,
            quality: codec.quality,
            animation: codec.animation,
            rgb_icc: codec.rgb_icc,
        })
        .collect()
}

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

#[derive(uniffi::Record)]
pub struct ImageSample {
    pub encoded: Vec<u8>,
    pub estimated_bytes: u64,
}

/// A single-use cancellation handle for a private comparison render.
/// No destination or staging directory crosses this boundary.
#[derive(uniffi::Object)]
pub struct PreviewRender {
    cancelled: AtomicBool,
}

#[uniffi::export]
impl PreviewRender {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            cancelled: AtomicBool::new(false),
        })
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Release);
    }

    pub fn render(&self, source: String, options: ImageExport) -> Option<ImageSample> {
        let cancelled = || self.cancelled.load(Ordering::Acquire);
        let (encoded, estimated_bytes) =
            plims_core::fit::preview(source.as_ref(), options, cancelled).ok()?;
        (!cancelled()).then_some(ImageSample {
            encoded,
            estimated_bytes,
        })
    }
}
