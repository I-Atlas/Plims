//! A byte limit applies to the complete file, independently of codec quality
//! and explicitly requested geometry. Each trial starts from the original.
use std::io::{self, Write};
use std::path::Path;
use std::time::{Duration, Instant};

use crate::catalog::Format;
use crate::images::{Compression, Geometry, IMAGE_CODECS, ImageExport, by_type};
use crate::output::OutputError;
use plims_media::{DecodeLimits, ExportImage, Image, MediaError, decode};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SizeLimit {
    pub bytes: u64,
    pub allow_resize: bool,
}

impl SizeLimit {
    pub(crate) fn check(self, bytes: u64) -> Result<(), OutputError> {
        if bytes > self.bytes {
            Err(OutputError::TargetUnreachable)
        } else {
            Ok(())
        }
    }
}

fn prepare(
    image: Image,
    options: ImageExport,
    format: Format,
    edge: u32,
    limits: DecodeLimits,
    check: impl Fn() -> Result<(), MediaError> + Copy,
) -> Result<ExportImage, MediaError> {
    let (width, height) = options.geometry.bounds(image.info);
    let image = match options.geometry {
        Geometry::Crop { width, height } => image.center_crop(width, height, check)?,
        _ => image,
    };
    image.into_export(
        options.encoding(format),
        width.min(edge),
        height.min(edge),
        limits,
        check,
    )
}

/// Measure complete encoder output, including alpha and ICC chunks. Only the
/// selected settings go to the journalled, independently verified stage.
#[derive(Default)]
struct Counter(u64);

impl Write for Counter {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.0 += buf.len() as u64;
        Ok(buf.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn dimensions(image: &Image, geometry: Geometry) -> (u32, u32) {
    match geometry {
        Geometry::Crop { width, height } => (width, height),
        _ => {
            let (width, height) = geometry.bounds(image.info);
            image.info.fitted_size(width, height)
        }
    }
}

pub(crate) fn select(
    image: Image,
    compression: Compression,
    format: Format,
    limits: DecodeLimits,
    check: impl Fn() -> Result<(), MediaError> + Copy,
    mut reload: impl FnMut() -> Result<Image, MediaError>,
) -> Result<ExportImage, OutputError> {
    let options = compression.options;
    let (width, height) = dimensions(&image, options.geometry);
    let mut edge = width.max(height);
    let mut first = options;
    if compression.lossless_first.is_some() {
        first.quality = None;
    }
    let mut export = prepare(image, first, format, u32::MAX, limits, check)?;
    let Some(limit) = options.fit else {
        return Ok(export);
    };
    let mut remaining = 10_u8;
    let mut resized = false;
    let measure = |export: &ExportImage, remaining: &mut u8| -> Result<u64, MediaError> {
        *remaining -= 1;
        let mut size = Counter::default();
        export.encode(&mut size, check, |_| {})?;
        Ok(size.0)
    };
    if compression.lossless_first.is_some() {
        if measure(&export, &mut remaining)? <= limit.bytes {
            return Ok(export);
        }
        drop(export);
        export = prepare(reload()?, options, format, u32::MAX, limits, check)?;
    }
    loop {
        let mut bytes = measure(&export, &mut remaining)?;
        if bytes <= limit.bytes {
            return Ok(export);
        }
        if let Some(ceiling) = export.quality()
            && ceiling > 35
            && remaining > 0
        {
            // Search the quality range at the requested dimensions before
            // considering any additional reduction in resolution.
            let (mut low, mut high) = (35, ceiling);
            export.set_quality(low)?;
            bytes = measure(&export, &mut remaining)?;
            if bytes <= limit.bytes {
                while high - low > 1 && remaining > 0 {
                    let mid = low + (high - low) / 2;
                    export.set_quality(mid)?;
                    if measure(&export, &mut remaining)? <= limit.bytes {
                        low = mid;
                    } else {
                        high = mid;
                    }
                }
                export.set_quality(low)?;
                return Ok(export);
            }
        }
        if !limit.allow_resize || edge <= 1 || remaining == 0 {
            return Err(OutputError::TargetUnreachable);
        }
        // Size roughly follows pixel count. Leave a margin for fixed overhead.
        // Derive each scale from original pixels and preserve any requested crop.
        let ratio = (limit.bytes as f64 / bytes as f64).sqrt() * 0.94;
        // Flat graphics can grow after filtering introduces new colors.
        // Make forward progress even when pixel count predicts size poorly.
        let ratio = if resized { ratio.min(0.5) } else { ratio };
        edge = ((edge as f64 * ratio) as u32).clamp(1, edge - 1);
        resized = true;
        drop(export);
        check()?;
        export = prepare(reload()?, options, format, edge, limits, check)?;
    }
}

/// A comparison uses the requested quality before size fitting. It has no
/// destination, no job and no publication path. Projected bytes are advisory.
pub fn preview(
    source: &Path,
    options: ImageExport,
    cancelled: impl Fn() -> bool,
) -> Result<(Vec<u8>, u64), MediaError> {
    const EDGE: u32 = 1280;
    let limits = DecodeLimits::default();
    let start = Instant::now();
    let check = || {
        if cancelled() {
            Err(MediaError::Cancelled)
        } else if start.elapsed() >= Duration::from_secs(10) {
            Err(MediaError::Timeout)
        } else {
            Ok(())
        }
    };
    let image = decode(source, limits, check)?;
    let format = by_type(image.info.media_type)
        .ok_or(MediaError::Unsupported)?
        .format;
    options
        .validate(&[format], IMAGE_CODECS)
        .map_err(|_| MediaError::InvalidInput)?;
    let options = options.adapted(&image, format).options;
    let (w, h) = dimensions(&image, options.geometry);
    let export = prepare(image, options, format, EDGE, limits, check)?;
    let mut buffer = vec![0u8; 8 * 1024 * 1024];
    let mut bounded = io::Cursor::new(buffer.as_mut_slice());
    export.encode(&mut bounded, check, |_| {})?;
    check()?;
    let length = bounded.position() as usize;
    buffer.truncate(length);
    let scale = (f64::from(w.max(h)) / f64::from(EDGE)).max(1.0);
    let estimate = (buffer.len() as f64 * scale * scale).ceil() as u64;
    Ok((buffer, estimate))
}
