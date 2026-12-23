use image::metadata::Orientation;
use png::{BitDepth, ColorType};
use zune_core::{bytestream::ZCursor, colorspace::ColorSpace, options::DecoderOptions};
use zune_jpeg::{JpegDecoder, ScanlineReadStatus, ScanlineStatus, errors::DecodeErrors};

use super::{DecodeLimits, Image, ImageInfo, MediaError, SCRATCH, buffer};

fn malformed(error: DecodeErrors) -> MediaError {
    match error {
        DecodeErrors::Unsupported(_) => MediaError::Unsupported,
        _ => MediaError::Corrupt,
    }
}

pub(super) fn decode(
    data: &[u8],
    limits: DecodeLimits,
    check: impl Fn() -> Result<(), MediaError>,
) -> Result<Image, MediaError> {
    // The cursor borrows the input. APP segments may also be retained as metadata.
    let overhead = data.len().saturating_mul(2).saturating_add(SCRATCH);
    // The metadata snapshot can transiently duplicate all retained segments.
    if overhead.saturating_add(data.len()) > limits.memory {
        return Err(MediaError::MemoryLimit);
    }
    let options = DecoderOptions::default()
        .set_strict_mode(true)
        .set_max_width(u16::MAX as usize)
        .set_max_height(u16::MAX as usize)
        .jpeg_set_out_colorspace(ColorSpace::RGB);
    let mut decoder = JpegDecoder::new_with_options(ZCursor::new(data), options);
    decoder.decode_headers().map_err(malformed)?;
    let (width, height) = decoder.dimensions().ok_or(MediaError::Corrupt)?;
    if width == 0 || height == 0 {
        return Err(MediaError::Unsupported);
    }
    if width as u64 * height as u64 > limits.pixels {
        return Err(MediaError::PixelLimit);
    }
    let input = decoder.input_colorspace().ok_or(MediaError::Corrupt)?;
    let metadata = decoder.info().ok_or(MediaError::Corrupt)?;
    if !matches!(
        input,
        ColorSpace::RGB | ColorSpace::YCbCr | ColorSpace::Luma
    ) || !metadata.gain_map_info.is_empty()
        || metadata.multi_picture_information.is_some()
    {
        // A gain map or another MPF image would disappear in a still export.
        return Err(MediaError::UnsupportedColor);
    }
    drop(metadata);
    let color = match decoder.output_colorspace() {
        Some(ColorSpace::RGB) => ColorType::Rgb,
        Some(ColorSpace::Luma) => ColorType::Grayscale,
        _ => return Err(MediaError::Unsupported),
    };
    let orientation = decoder
        .exif()
        .and_then(|exif| Orientation::from_exif_chunk(exif))
        .unwrap_or(Orientation::NoTransforms);
    let icc = super::rgb_profile(decoder.icc_profile())?;
    let stride = width * color.samples();
    let size = stride.checked_mul(height).ok_or(MediaError::MemoryLimit)?;
    // Progressive and multi-scan JPEGs may buffer i16 coefficients for each
    // input component up to the padded MCU boundary before yielding any rows.
    let components = input.num_components();
    let coefficients = width
        .next_multiple_of(32)
        .saturating_mul(height.next_multiple_of(32))
        .saturating_mul(components * 2);
    if overhead.saturating_add(size).saturating_add(coefficients) > limits.memory {
        return Err(MediaError::MemoryLimit);
    }
    check()?;
    let mut pixels = buffer(size)?;
    {
        let mut scan = decoder.scanline_output();
        for row in pixels.chunks_exact_mut(stride) {
            check()?;
            if scan.read_scanlines(row, stride).map_err(malformed)?
                != (ScanlineReadStatus::RowsProcessed { rows: 1 })
            {
                return Err(MediaError::Corrupt);
            }
        }
        if scan.finish().map_err(malformed)? != ScanlineStatus::Complete {
            return Err(MediaError::Corrupt);
        }
    }
    drop(decoder);
    Image {
        info: ImageInfo {
            media_type: "image/jpeg",
            width: width as u32,
            height: height as u32,
            bytes: data.len() as u64,
            transparent: false,
        },
        color,
        depth: BitDepth::Eight,
        pixels,
        icc,
        lossy: true,
    }
    .orient(orientation, limits, check)
}
