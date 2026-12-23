use std::io::Cursor;

use image::metadata::Orientation;
use image_webp::WebPDecoder;
use png::{BitDepth, ColorType};

use super::{DecodeLimits, Image, ImageInfo, MediaError, SCRATCH, buffer, rgb_profile};

/// Check RIFF boundaries before the codec can allocate from metadata lengths.
/// VP8X has a separate canvas size. A larger nested VP8 frame must not reach
/// the decoder under a smaller canvas's resource budget.
fn validate(data: &[u8], dimensions: (u32, u32)) -> Result<(), MediaError> {
    let riff = u32::from_le_bytes(data[4..8].try_into().unwrap());
    if u64::from(riff) + 8 != data.len() as u64 {
        return Err(MediaError::Corrupt);
    }
    let mut rest = &data[12..];
    let mut frame = false;
    while !rest.is_empty() {
        let header = rest.get(..8).ok_or(MediaError::Corrupt)?;
        let size = u32::from_le_bytes(header[4..].try_into().unwrap()) as usize;
        let payload = rest[8..].get(..size).ok_or(MediaError::Corrupt)?;
        rest = rest.get(8 + size + size % 2..).ok_or(MediaError::Corrupt)?;
        match &header[..4] {
            b"ANIM" | b"ANMF" => return Err(MediaError::Unsupported),
            b"VP8 " | b"VP8L" => {
                if frame {
                    return Err(MediaError::Corrupt);
                }
                frame = true;
                let coded = if &header[..4] == b"VP8 " {
                    let wh = payload.get(6..10).ok_or(MediaError::Corrupt)?;
                    let width = u16::from_le_bytes([wh[0], wh[1]]) & 0x3fff;
                    let height = u16::from_le_bytes([wh[2], wh[3]]) & 0x3fff;
                    (u32::from(width), u32::from(height))
                } else {
                    if payload.first() != Some(&0x2f) {
                        return Err(MediaError::Corrupt);
                    }
                    let packed = u32::from_le_bytes(
                        payload
                            .get(1..5)
                            .ok_or(MediaError::Corrupt)?
                            .try_into()
                            .unwrap(),
                    );
                    ((packed & 0x3fff) + 1, ((packed >> 14) & 0x3fff) + 1)
                };
                if coded != dimensions {
                    return Err(MediaError::Corrupt);
                }
            }
            _ => {}
        }
    }
    if !frame {
        return Err(MediaError::Corrupt);
    }
    Ok(())
}

pub(super) fn decode(
    data: &[u8],
    limits: DecodeLimits,
    check: impl Fn() -> Result<(), MediaError>,
) -> Result<Image, MediaError> {
    let mut decoder = WebPDecoder::new(Cursor::new(data)).map_err(|_| MediaError::Corrupt)?;
    if decoder.is_animated() {
        return Err(MediaError::Unsupported);
    }
    let (width, height) = decoder.dimensions();
    let area = u64::from(width) * u64::from(height);
    if area > limits.pixels || width > 16384 || height > 16384 {
        return Err(MediaError::PixelLimit);
    }
    validate(data, (width, height))?;
    check()?;
    // Allow room for decoded/auxiliary planes, padded macroblocks, a retained
    // metadata chunk and the encoded bytes while the reader is alive.
    let padded = width.next_multiple_of(16) as usize * height.next_multiple_of(16) as usize;
    let peak = padded
        .saturating_mul(16)
        .saturating_add(data.len().saturating_mul(2))
        .saturating_add(SCRATCH);
    if peak > limits.memory {
        return Err(MediaError::MemoryLimit);
    }
    decoder.set_memory_limit(data.len());
    let orientation = decoder
        .exif_metadata()
        .map_err(|_| MediaError::Corrupt)?
        .as_deref()
        .and_then(|exif| {
            Orientation::from_exif_chunk(exif.strip_prefix(b"Exif\0\0").unwrap_or(exif))
        })
        .unwrap_or(Orientation::NoTransforms);
    let icc = rgb_profile(decoder.icc_profile().map_err(|_| MediaError::Corrupt)?)?;
    let lossy = decoder.is_lossy();
    let alpha = decoder.has_alpha();
    let color = if alpha {
        ColorType::Rgba
    } else {
        ColorType::Rgb
    };
    let mut pixels = buffer(
        decoder
            .output_buffer_size()
            .ok_or(MediaError::MemoryLimit)?,
    )?;
    check()?;
    decoder
        .read_image(&mut pixels)
        .map_err(|_| MediaError::Corrupt)?;
    check()?;
    let transparent = alpha && pixels.as_chunks::<4>().0.iter().any(|p| p[3] != 255);
    Image {
        info: ImageInfo {
            media_type: "image/webp",
            width,
            height,
            bytes: data.len() as u64,
            transparent,
        },
        color,
        depth: BitDepth::Eight,
        pixels,
        icc,
        lossy,
    }
    .orient(orientation, limits, check)
}
