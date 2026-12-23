//! image-webp 0.2.5 converts only complete 2 × 2 RGB groups and initializes
//! other samples in the VP8 blocks to zero. Replicate edge pixels to complete
//! each 16 × 16 block before encoding. The coded block grid is unchanged when
//! the VP8 keyframe's display dimensions are set back to the original size.
//! Keep the alpha plane at its exact, unpadded dimensions throughout.

use std::io::Write;

use image_webp::{ColorType, EncoderParams, WebPEncoder};

use super::{Image, MediaError, buffer};

fn chunk_bytes(length: usize) -> usize {
    8 + length.next_multiple_of(2)
}

fn write_chunk(out: &mut impl Write, name: &[u8; 4], bytes: &[u8]) -> std::io::Result<()> {
    out.write_all(name)?;
    out.write_all(&(bytes.len() as u32).to_le_bytes())?;
    out.write_all(bytes)?;
    if bytes.len() % 2 == 1 {
        out.write_all(&[0])?;
    }
    Ok(())
}

fn frame<'a>(container: &'a mut [u8], kind: &[u8; 4]) -> Result<&'a mut [u8], MediaError> {
    if container.get(12..16) != Some(kind) || container.len() < 30 {
        return Err(MediaError::Encode);
    }
    let size = u32::from_le_bytes(container[16..20].try_into().unwrap()) as usize;
    container[20..]
        .get_mut(..size)
        .filter(|x| x.len() >= 10)
        .ok_or(MediaError::Encode)
}

fn encode_alpha(image: &Image) -> Result<Vec<u8>, MediaError> {
    let (w, h) = (image.info.width, image.info.height);
    let alpha: Vec<_> = image.pixels.iter().skip(3).step_by(4).copied().collect();
    let mut encoded = Vec::new();
    WebPEncoder::new(&mut encoded)
        .encode(&alpha, w, h, ColorType::L8)
        .map_err(|_| MediaError::Encode)?;
    // The compressed ALPH representation is the VP8L green channel without
    // the 5-byte signature and dimension header. The first byte selects VP8L.
    let payload = frame(&mut encoded, b"VP8L")?;
    payload[4] = 1;
    Ok(payload[4..].to_vec())
}

pub(super) fn lossy(
    image: &Image,
    quality: u8,
    mut out: impl Write,
    check: impl Fn() -> Result<(), MediaError>,
) -> Result<(), MediaError> {
    let (w, h) = (image.info.width, image.info.height);
    let (pw, ph) = (w.next_multiple_of(16), h.next_multiple_of(16));
    let mut rgb = buffer((pw * ph * 3) as usize)?;
    let channels = image.color.samples();
    for (y, row) in rgb.chunks_exact_mut(pw as usize * 3).enumerate() {
        check()?;
        let source = &image.pixels[y.min(h as usize - 1) * w as usize * channels..];
        for (x, pixel) in row.as_chunks_mut::<3>().0.iter_mut().enumerate() {
            let from = x.min(w as usize - 1) * channels;
            pixel.copy_from_slice(&source[from..from + 3]);
        }
    }
    let mut params = EncoderParams::default();
    params.use_lossy = true;
    params.lossy_quality = quality;
    let mut encoded = Vec::new();
    let mut writer = WebPEncoder::new(&mut encoded);
    writer.set_params(params);
    writer
        .encode(&rgb, pw, ph, ColorType::Rgb8)
        .map_err(|_| MediaError::Encode)?;
    drop(rgb);
    check()?;
    let vp8 = frame(&mut encoded, b"VP8 ")?;
    vp8[6..8].copy_from_slice(&(w as u16).to_le_bytes());
    vp8[8..10].copy_from_slice(&(h as u16).to_le_bytes());
    if !image.info.transparent && image.icc.is_none() {
        return out.write_all(&encoded).map_err(|_| MediaError::Encode);
    }
    let alpha = image
        .info
        .transparent
        .then(|| encode_alpha(image))
        .transpose()?;
    check()?;
    let mut header = [0; 10];
    header[0] = (u8::from(image.icc.is_some()) << 5) | (u8::from(alpha.is_some()) << 4);
    header[4..7].copy_from_slice(&(w - 1).to_le_bytes()[..3]);
    header[7..10].copy_from_slice(&(h - 1).to_le_bytes()[..3]);
    let size = 4
        + chunk_bytes(header.len())
        + chunk_bytes(vp8.len())
        + image.icc.as_ref().map_or(0, |p| chunk_bytes(p.len()))
        + alpha.as_ref().map_or(0, |p| chunk_bytes(p.len()));
    let write = || -> std::io::Result<()> {
        out.write_all(b"RIFF")?;
        out.write_all(&(size as u32).to_le_bytes())?;
        out.write_all(b"WEBP")?;
        write_chunk(&mut out, b"VP8X", &header)?;
        if let Some(icc) = &image.icc {
            write_chunk(&mut out, b"ICCP", icc)?;
        }
        if let Some(alpha) = alpha {
            write_chunk(&mut out, b"ALPH", &alpha)?;
        }
        write_chunk(&mut out, b"VP8 ", vp8)
    };
    write().map_err(|_| MediaError::Encode)
}
