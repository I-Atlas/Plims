//! Local still image adapters. No URL handlers, subprocesses or arbitrary options.

mod content;
mod export;
mod jpeg;
mod webp;
mod webp_decode;
mod webp_encode;
pub use content::ImageContent;
pub use export::{Encoding, ExportImage};
pub use webp::WebpImage;

use std::fs::{File, OpenOptions};
use std::io::{Cursor, Read, Write};
use std::path::Path;
use std::time::Duration;

use image::metadata::Orientation;
use png::{BitDepth, ColorType, DecodingError, InterlaceInfo};
use serde::Serialize;
use thiserror::Error;

const SIGNATURE: &[u8] = b"\x89PNG\r\n\x1a\n";
const MIB: usize = 1024 * 1024;
const SCRATCH: usize = 16 * MIB;

#[derive(Clone, Copy, Debug)]
pub struct DecodeLimits {
    pub input_bytes: u64,
    pub pixels: u64,
    pub memory: usize,
    pub timeout: Duration,
}

impl Default for DecodeLimits {
    fn default() -> Self {
        Self {
            input_bytes: 32 * MIB as u64,
            pixels: 24_000_000,
            memory: 256 * MIB,
            timeout: Duration::from_secs(30),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Error)]
pub enum MediaError {
    #[error("select a regular local file")]
    InvalidInput,
    #[error("crop dimensions must fit the oriented source image")]
    InvalidCrop,
    #[error("cannot read the selected file")]
    Read,
    #[error("use a supported still PNG, JPEG or WebP image")]
    Unsupported,
    #[error("select a background before exporting transparency to JPEG")]
    BackgroundRequired,
    #[error("this color profile or bit depth cannot be preserved with those options")]
    UnsupportedColor,
    #[error("image data is incomplete or invalid")]
    Corrupt,
    #[error("encoded input exceeds the byte limit")]
    InputLimit,
    #[error("image exceeds the pixel limit")]
    PixelLimit,
    #[error("image exceeds the memory budget")]
    MemoryLimit,
    #[error("codec exceeded its time budget")]
    Timeout,
    #[error("processing cancelled")]
    Cancelled,
    #[error("could not write the encoded image")]
    Encode,
}

impl MediaError {
    pub fn code(self) -> &'static str {
        match self {
            Self::InvalidInput => "invalid_input",
            Self::InvalidCrop => "invalid_crop",
            Self::Read => "read_failed",
            Self::Unsupported => "unsupported_media",
            Self::BackgroundRequired => "background_required",
            Self::UnsupportedColor => "unsupported_color",
            Self::Corrupt => "corrupt_media",
            Self::InputLimit => "input_limit",
            Self::PixelLimit => "pixel_limit",
            Self::MemoryLimit => "memory_limit",
            Self::Timeout => "timeout",
            Self::Cancelled => "cancelled",
            Self::Encode => "encode_failed",
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
pub struct ImageInfo {
    pub media_type: &'static str,
    pub width: u32,
    pub height: u32,
    pub bytes: u64,
    pub transparent: bool,
}

#[derive(Debug)]
pub struct Image {
    pub info: ImageInfo,
    color: ColorType,
    depth: BitDepth,
    pixels: Vec<u8>,
    icc: Option<Vec<u8>>,
    lossy: bool,
}

// Preserve bounded RGB profiles without converting color spaces.
fn rgb_profile(profile: Option<Vec<u8>>) -> Result<Option<Vec<u8>>, MediaError> {
    if let Some(data) = &profile
        && (!(128..=MIB).contains(&data.len())
            || data[16..20] != *b"RGB "
            || data[36..40] != *b"acsp"
            || u32::from_be_bytes(data[..4].try_into().unwrap()) as usize != data.len())
    {
        return Err(MediaError::UnsupportedColor);
    }
    Ok(profile)
}

impl Image {
    /// Normalize the native samples once. Neither the PNG nor the WebP writer
    /// carries the original orientation tag into the encoded result.
    fn orient(
        mut self,
        orientation: Orientation,
        limits: DecodeLimits,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<Self, MediaError> {
        use Orientation::*;
        check()?;
        if orientation == NoTransforms {
            return Ok(self);
        }

        let (width, height) = (self.info.width as usize, self.info.height as usize);
        if matches!(
            orientation,
            Rotate90 | Rotate270 | Rotate90FlipH | Rotate270FlipH
        ) {
            std::mem::swap(&mut self.info.width, &mut self.info.height);
        }
        let bytes = self.color.samples() * (self.depth as usize / 8);
        let stride = self.info.width as usize * bytes;
        let needed = self
            .pixel_bytes()
            .saturating_mul(2)
            .saturating_add(self.info.bytes as usize)
            .saturating_add(SCRATCH);
        if stride > SCRATCH / 8 || needed > limits.memory {
            return Err(MediaError::MemoryLimit);
        }
        let mut upright = buffer(self.pixel_bytes())?;
        for (y, row) in upright.chunks_exact_mut(stride).enumerate() {
            check()?;
            for (x, pixel) in row.chunks_exact_mut(bytes).enumerate() {
                // Map display coordinates back to the stored sample grid.
                let (sx, sy) = match orientation {
                    NoTransforms => (x, y),
                    FlipHorizontal => (width - 1 - x, y),
                    Rotate180 => (width - 1 - x, height - 1 - y),
                    FlipVertical => (x, height - 1 - y),
                    Rotate90FlipH => (y, x),
                    Rotate90 => (y, height - 1 - x),
                    Rotate270FlipH => (width - 1 - y, height - 1 - x),
                    Rotate270 => (width - 1 - y, x),
                };
                let offset = (sy * width + sx) * bytes;
                pixel.copy_from_slice(&self.pixels[offset..offset + bytes]);
            }
        }
        check()?;
        self.pixels = upright;
        Ok(self)
    }

    pub fn same_pixels(&self, other: &Self) -> bool {
        self.info.width == other.info.width
            && self.info.height == other.info.height
            && self.color == other.color
            && self.depth == other.depth
            && self.icc == other.icc
            && self.pixels == other.pixels
    }

    pub fn pixel_bytes(&self) -> usize {
        self.pixels.len()
    }

    pub fn encode(
        &self,
        destination: impl Write,
        check: impl Fn() -> Result<(), MediaError>,
        mut progress: impl FnMut(u32),
    ) -> Result<(), MediaError> {
        let mut info = png::Info::with_size(self.info.width, self.info.height);
        info.icc_profile = self.icc.as_deref().map(Into::into);
        let mut encoder =
            png::Encoder::with_info(destination, info).map_err(|_| MediaError::Encode)?;
        encoder.set_color(self.color);
        encoder.set_depth(self.depth);
        let mut writer = encoder.write_header().map_err(|_| MediaError::Encode)?;
        let mut stream = writer.stream_writer().map_err(|_| MediaError::Encode)?;
        let stride = self.pixels.len() / self.info.height as usize;
        for (i, row) in self.pixels.chunks_exact(stride).enumerate() {
            check()?;
            stream.write_all(row).map_err(|_| MediaError::Encode)?;
            progress(i as u32 + 1);
        }
        stream.finish().map_err(|_| MediaError::Encode)?;
        writer.finish().map_err(|_| MediaError::Encode)
    }
}

pub fn local_path(path: &Path) -> bool {
    let name = path.to_string_lossy();
    !name.is_empty()
        && !name.starts_with(['-', '\\'])
        && !name.starts_with("//")
        && !name.contains("://")
        && !name.starts_with("file:")
        && !name.starts_with("data:")
        && !name.starts_with("http:")
        && !name.starts_with("https:")
}

/// Open a regular, local input without following a final symlink.
pub fn open_input(path: &Path) -> Result<File, MediaError> {
    if !local_path(path) {
        return Err(MediaError::InvalidInput);
    }
    let metadata = path.symlink_metadata().map_err(|_| MediaError::Read)?;
    if !metadata.is_file() {
        return Err(MediaError::InvalidInput);
    }
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    options.open(path).map_err(|_| MediaError::Read)
}

pub fn decode(
    path: &Path,
    limits: DecodeLimits,
    check: impl Fn() -> Result<(), MediaError>,
) -> Result<Image, MediaError> {
    check()?;
    decode_file(open_input(path)?, limits, check)
}

/// Decode an already opened, authorized file from byte zero.
pub fn decode_file(
    mut file: File,
    limits: DecodeLimits,
    check: impl Fn() -> Result<(), MediaError>,
) -> Result<Image, MediaError> {
    check()?;
    let metadata = file.metadata().map_err(|_| MediaError::Read)?;
    if !metadata.is_file() {
        return Err(MediaError::InvalidInput);
    }
    let bytes = metadata.len();
    if bytes > limits.input_bytes {
        return Err(MediaError::InputLimit);
    }
    let size = usize::try_from(bytes).map_err(|_| MediaError::MemoryLimit)?;
    if size.saturating_add(SCRATCH) > limits.memory {
        return Err(MediaError::MemoryLimit);
    }
    let mut data = buffer(size)?;
    for chunk in data.chunks_mut(64 * 1024) {
        check()?;
        file.read_exact(chunk).map_err(|_| MediaError::Read)?;
    }
    if file.read(&mut [0]).map_err(|_| MediaError::Read)? != 0 {
        return Err(MediaError::Read);
    }
    drop(file);
    decode_bytes(&data, limits, check)
}

fn buffer(size: usize) -> Result<Vec<u8>, MediaError> {
    let mut data = Vec::new();
    data.try_reserve_exact(size)
        .map_err(|_| MediaError::MemoryLimit)?;
    data.resize(size, 0);
    Ok(data)
}

fn malformed(error: DecodingError) -> MediaError {
    match error {
        DecodingError::LimitsExceeded => MediaError::MemoryLimit,
        _ => MediaError::Corrupt,
    }
}

fn has_transparency(color: ColorType, depth: BitDepth, pixels: &[u8]) -> bool {
    match color {
        ColorType::GrayscaleAlpha | ColorType::Rgba => {
            let bytes = if depth == BitDepth::Sixteen { 2 } else { 1 };
            pixels.chunks_exact(color.samples() * bytes).any(|pixel| {
                pixel[pixel.len() - bytes..]
                    .iter()
                    .any(|&value| value != 255)
            })
        }
        _ => false,
    }
}

fn decode_bytes(
    data: &[u8],
    limits: DecodeLimits,
    check: impl Fn() -> Result<(), MediaError>,
) -> Result<Image, MediaError> {
    if data.starts_with(b"\xff\xd8") {
        return jpeg::decode(data, limits, check);
    }
    if data.starts_with(b"RIFF") && data.get(8..12) == Some(b"WEBP") {
        return webp_decode::decode(data, limits, check);
    }
    if !data.starts_with(SIGNATURE) {
        return Err(MediaError::Unsupported);
    }
    let mut decoder =
        png::Decoder::new_with_limits(Cursor::new(data), png::Limits { bytes: SCRATCH });
    decoder.set_ignore_text_chunk(true);
    decoder.set_transformations(png::Transformations::EXPAND);
    let header = decoder.read_header_info().map_err(malformed)?;
    let (width, height) = (header.width, header.height);
    if u64::from(width) * u64::from(height) > limits.pixels {
        return Err(MediaError::PixelLimit);
    }
    check()?;
    // Refuse extreme scanlines before the decoder allocates its row buffers.
    if width as usize > SCRATCH / 8 {
        return Err(MediaError::MemoryLimit);
    }
    let mut reader = decoder.read_info().map_err(malformed)?;
    if reader.info().animation_control.is_some() {
        return Err(MediaError::Unsupported);
    }
    let metadata = reader.info();
    if metadata.mastering_display_color_volume.is_some()
        || metadata.content_light_level.is_some()
        || metadata.coding_independent_code_points.is_some()
        || (metadata.srgb.is_none()
            && metadata.icc_profile.is_none()
            && (metadata.chrm_chunk.is_some()
                || metadata
                    .gama_chunk
                    .is_some_and(|gamma| gamma.into_scaled() != 45455)))
    {
        return Err(MediaError::UnsupportedColor);
    }
    if metadata
        .icc_profile
        .as_ref()
        .is_some_and(|icc| icc.len() > MIB)
    {
        return Err(MediaError::UnsupportedColor);
    }
    let icc = rgb_profile(metadata.icc_profile.as_deref().map(ToOwned::to_owned))?;
    let size = reader.output_buffer_size().ok_or(MediaError::MemoryLimit)?;
    let needed = size.saturating_add(data.len()).saturating_add(SCRATCH);
    if needed > limits.memory {
        return Err(MediaError::MemoryLimit);
    }
    let (color, depth) = reader.output_color_type();
    let row_size = size / height as usize;
    if row_size > SCRATCH / 8 {
        return Err(MediaError::MemoryLimit);
    }
    let mut pixels = buffer(size)?;
    // Check between scanlines even for highly compressible inputs.
    if reader.info().interlaced {
        let bits = color.samples() as u8 * depth as u8;
        while let Some(row) = reader.next_interlaced_row().map_err(malformed)? {
            check()?;
            let InterlaceInfo::Adam7(pass) = row.interlace() else {
                return Err(MediaError::Corrupt);
            };
            png::expand_interlaced_row(&mut pixels, row_size, row.data(), pass, bits);
        }
    } else {
        for row in pixels.chunks_exact_mut(row_size) {
            check()?;
            let decoded = reader
                .next_row()
                .map_err(malformed)?
                .ok_or(MediaError::Corrupt)?;
            if decoded.data().len() != row.len() {
                return Err(MediaError::Corrupt);
            }
            row.copy_from_slice(decoded.data());
        }
    }
    reader.finish().map_err(malformed)?;
    let orientation = reader
        .info()
        .exif_metadata
        .as_deref()
        .and_then(Orientation::from_exif_chunk)
        .unwrap_or(Orientation::NoTransforms);
    drop(reader);
    check()?;
    let transparent = has_transparency(color, depth, &pixels);
    check()?;
    Image {
        info: ImageInfo {
            media_type: "image/png",
            width,
            height,
            bytes: data.len() as u64,
            transparent,
        },
        color,
        depth,
        pixels,
        icc,
        lossy: false,
    }
    .orient(orientation, limits, check)
}

#[cfg(test)]
mod tests {
    use super::*;

    const CORNERS: &[u8] = include_bytes!("../../../specs/fixtures/corners.png");
    const EXPECTED: &[u8] = include_bytes!("../../../specs/fixtures/corners.rgba");

    #[test]
    fn normalize_every_png_orientation_once_without_losing_16_bit_samples() {
        let samples = |order: [u8; 6]| {
            order
                .into_iter()
                .flat_map(|v| [v, 255 - v])
                .collect::<Vec<_>>()
        };
        for (tag, order) in [
            (1, [1, 2, 3, 4, 5, 6]),
            (2, [3, 2, 1, 6, 5, 4]),
            (3, [6, 5, 4, 3, 2, 1]),
            (4, [4, 5, 6, 1, 2, 3]),
            (5, [1, 4, 2, 5, 3, 6]),
            (6, [4, 1, 5, 2, 6, 3]),
            (7, [6, 3, 5, 2, 4, 1]),
            (8, [3, 6, 2, 5, 1, 4]),
        ] {
            let mut info = png::Info::with_size(3, 2);
            info.color_type = ColorType::Grayscale;
            info.bit_depth = BitDepth::Sixteen;
            // Little-endian TIFF with a single Orientation entry in IFD0.
            info.exif_metadata = Some(
                vec![
                    b'I', b'I', 42, 0, 8, 0, 0, 0, 1, 0, 0x12, 1, 3, 0, 1, 0, 0, 0, tag, 0, 0, 0,
                    0, 0, 0, 0,
                ]
                .into(),
            );
            let mut file = Vec::new();
            let mut writer = png::Encoder::with_info(&mut file, info)
                .unwrap()
                .write_header()
                .unwrap();
            writer
                .write_image_data(&samples([1, 2, 3, 4, 5, 6]))
                .unwrap();
            writer.finish().unwrap();
            let image = decode_bytes(&file, DecodeLimits::default(), || Ok(())).unwrap();
            let dimensions = if tag < 5 { (3, 2) } else { (2, 3) };
            assert_eq!((image.info.width, image.info.height), dimensions);
            assert_eq!(image.pixels, samples(order), "orientation {tag}");
            let mut output = Vec::new();
            image.encode(&mut output, || Ok(()), |_| {}).unwrap();
            let decoded = decode_bytes(&output, DecodeLimits::default(), || Ok(())).unwrap();
            assert!(image.same_pixels(&decoded));
        }
    }

    #[test]
    fn expand_adam7_scanlines_in_display_order() {
        // 3 × 2 grayscale PNG. Adam7 passes store [1], [3], [2], [4, 5, 6].
        let png = [
            137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 3, 0, 0, 0, 2,
            8, 0, 0, 0, 1, 207, 24, 9, 80, 0, 0, 0, 18, 73, 68, 65, 84, 120, 156, 99, 96, 100, 96,
            102, 96, 98, 96, 97, 101, 3, 0, 0, 78, 0, 22, 49, 33, 208, 44, 0, 0, 0, 0, 73, 69, 78,
            68, 174, 66, 96, 130,
        ];
        let image = decode_bytes(&png, DecodeLimits::default(), || Ok(())).unwrap();
        assert_eq!(image.pixels, [1, 2, 3, 4, 5, 6]);
    }

    #[test]
    fn upright_grayscale_jpeg_keeps_dimensions() {
        let mut file = Vec::new();
        image::codecs::jpeg::JpegEncoder::new(&mut file)
            .encode(&[128; 6], 3, 2, image::ExtendedColorType::L8)
            .unwrap();
        let image = decode_bytes(&file, DecodeLimits::default(), || Ok(())).unwrap();
        assert_eq!((image.info.width, image.info.height), (3, 2));
        assert!(image.pixels.iter().all(|&sample| sample == 128));
    }

    #[test]
    fn exact_samples_survive_two_reads_and_lossless_encoding() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("α #$; (1).jpg");
        std::fs::write(&path, CORNERS).unwrap();
        let mut reference = None;
        for _ in 0..2 {
            let image = decode(&path, DecodeLimits::default(), || Ok(())).unwrap();
            assert_eq!(image.pixels, EXPECTED);
            assert_eq!((image.info.width, image.info.height), (3, 2));
            assert!(image.info.transparent);
            let mut out = Vec::new();
            let mut rows = Vec::new();
            image
                .encode(&mut out, || Ok(()), |row| rows.push(row))
                .unwrap();
            assert_eq!(rows, [1, 2]);
            assert_eq!(reference.get_or_insert_with(|| out.clone()), &out);
            let copy = decode_bytes(&out, DecodeLimits::default(), || Ok(())).unwrap();
            assert!(image.same_pixels(&copy));
            assert_eq!(std::fs::read(&path).unwrap(), CORNERS);
        }
    }
}
