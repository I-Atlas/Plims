//! Alpha-aware downsampling and verified lossless WebP export.

use std::fs::File;
use std::io::Write;

use png::{BitDepth, ColorType};

use super::{DecodeLimits, Encoding, ExportImage, Image, ImageInfo, MediaError, SCRATCH, buffer};

/// Web ready keeps its original geometry guard and unconditionally selects
/// the lossless encoder. Manual exports use their own validated dimensions.
#[derive(Debug)]
pub struct WebpImage(ExportImage);

impl ImageInfo {
    /// Match the exact rounding used by the area filter for output previews.
    pub fn fitted_size(self, max_width: u32, max_height: u32) -> (u32, u32) {
        fit(self.width, self.height, max_width, max_height)
    }
}

fn fit(w: u32, h: u32, max_w: u32, max_h: u32) -> (u32, u32) {
    if w <= max_w && h <= max_h {
        return (w, h);
    }
    let (w, h, max_w, max_h) = (
        u64::from(w),
        u64::from(h),
        u64::from(max_w),
        u64::from(max_h),
    );
    if w * max_h >= h * max_w {
        (max_w as u32, ((h * max_w + w / 2) / w).max(1) as u32)
    } else {
        (((w * max_h + h / 2) / h).max(1) as u32, max_h as u32)
    }
}

// Use a common integer grid. For each output pixel the overlaps sum to the
// input extent, including when a source pixel straddles two output pixels.
fn overlaps(index: u32, input: u32, output: u32) -> impl Iterator<Item = (usize, u64)> {
    let step = u64::from(output);
    let start = u64::from(index) * u64::from(input);
    let end = start + u64::from(input);
    (start / step..end.div_ceil(step)).map(move |i| {
        let span = end.min((i + 1) * step) - start.max(i * step);
        (i as usize, span)
    })
}

impl Image {
    pub fn into_webp(
        self,
        max_width: u32,
        max_height: u32,
        limits: DecodeLimits,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<WebpImage, MediaError> {
        check()?;
        if !(1..=WebpImage::MAX_SIDE).contains(&max_width)
            || !(1..=WebpImage::MAX_SIDE).contains(&max_height)
        {
            return Err(MediaError::InvalidInput);
        }

        let image = self.fit_rgba(Encoding::Webp, max_width, max_height, limits, check)?;
        Ok(WebpImage(ExportImage {
            image,
            encoding: Encoding::Webp,
        }))
    }

    pub(super) fn fit_rgba(
        mut self,
        encoding: Encoding,
        max_width: u32,
        max_height: u32,
        limits: DecodeLimits,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<Self, MediaError> {
        let (w, h) = (self.info.width, self.info.height);
        let area = u64::from(w) * u64::from(h);
        // Allow room for 16-bit premultiplied samples and rounding in u64.
        if area > limits.pixels || area > u64::from(u32::MAX) / 2 {
            return Err(MediaError::PixelLimit);
        }
        let stride = self.color.samples() * (self.depth as usize / 8);
        if area == 0 || area * stride as u64 != self.pixels.len() as u64 {
            return Err(MediaError::Corrupt);
        }
        let (width, height) = self.info.fitted_size(max_width, max_height);
        let size = width as usize * height as usize * 4;
        // PNG and JPEG stream output. WebP also needs a transformed copy
        // and a growing frame buffer after the source has been released.
        let encoding_peak = match encoding {
            Encoding::Webp | Encoding::WebpLossy { .. } => 6 * size,
            Encoding::Png | Encoding::Jpeg { .. } => 2 * size,
        };
        let peak = self.pixel_bytes().saturating_add(size).max(encoding_peak);
        if peak.saturating_add(SCRATCH) > limits.memory {
            return Err(MediaError::MemoryLimit);
        }

        let unchanged = (width, height) == (w, h);
        if unchanged && self.color == ColorType::Rgba && self.depth == BitDepth::Eight {
            return Ok(self);
        }
        let mut pixels = buffer(size)?;
        for (y, row) in pixels.chunks_exact_mut(width as usize * 4).enumerate() {
            check()?;
            for (x, pixel) in row.as_chunks_mut::<4>().0.iter_mut().enumerate() {
                if unchanged {
                    let sample = self.rgba16((y * w as usize + x) * stride);
                    pixel.copy_from_slice(&sample.map(|v| ((v + 128) / 257) as u8));
                    pixel[3] = alpha8(sample[3], 1);
                    continue;
                }

                // Average premultiplied colors, then recover straight RGB for
                // WebP. This keeps invisible colors out of transparent edges.
                let mut rgb = [0u64; 3];
                let mut alpha = 0u64;
                for (sy, dy) in overlaps(y as u32, h, height) {
                    if x == 0 && sy % 4096 == 4095 {
                        check()?;
                    }
                    for (sx, dx) in overlaps(x as u32, w, width) {
                        let p = self.rgba16((sy * w as usize + sx) * stride);
                        let weight = p[3] * dx * dy;
                        alpha += weight;
                        for c in 0..3 {
                            rgb[c] += p[c] * weight;
                        }
                    }
                }
                if alpha != 0 {
                    let divisor = alpha * 257;
                    for c in 0..3 {
                        pixel[c] = ((rgb[c] + divisor / 2) / divisor) as u8;
                    }
                }
                pixel[3] = alpha8(alpha, area);
            }
        }
        check()?;
        self.info.width = width;
        self.info.height = height;
        self.pixels = pixels;
        self.depth = BitDepth::Eight;
        self.color = ColorType::Rgba;
        Ok(self)
    }

    pub(super) fn rgba16(&self, offset: usize) -> [u64; 4] {
        let p = &self.pixels[offset..];
        let sample = |i: usize| {
            if self.depth == BitDepth::Sixteen {
                u64::from(u16::from_be_bytes([p[i * 2], p[i * 2 + 1]]))
            } else {
                u64::from(p[i]) * 257
            }
        };
        match self.color {
            ColorType::Grayscale => [sample(0), sample(0), sample(0), 65535],
            ColorType::GrayscaleAlpha => [sample(0), sample(0), sample(0), sample(1)],
            ColorType::Rgb => [sample(0), sample(1), sample(2), 65535],
            ColorType::Rgba => [sample(0), sample(1), sample(2), sample(3)],
            ColorType::Indexed => unreachable!("PNG palettes are expanded by the decoder"),
        }
    }
}

// Preserve fractional coverage even at the ends of the 16-to-8-bit range.
fn alpha8(sum: u64, area: u64) -> u8 {
    if sum == 0 {
        0
    } else if sum == area * 65535 {
        255
    } else {
        let divisor = area * 257;
        ((sum + divisor / 2) / divisor).clamp(1, 254) as u8
    }
}

impl WebpImage {
    pub const MAX_SIDE: u32 = 1920;

    pub fn encode(
        &self,
        destination: impl Write,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<(), MediaError> {
        self.0.encode(destination, check, |_| {})
    }

    pub fn verify(
        &self,
        file: File,
        limits: DecodeLimits,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<ImageInfo, MediaError> {
        self.0.verify(file, limits, check)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;
    use std::io::Seek;

    fn row(color: ColorType, depth: BitDepth, data: &[u8]) -> Image {
        let bytes = color.samples() * (depth as usize / 8);
        Image {
            info: ImageInfo {
                media_type: "image/png",
                width: (data.len() / bytes) as u32,
                height: 1,
                bytes: 0,
                transparent: false,
            },
            color,
            depth,
            pixels: data.to_vec(),
            icc: None,
            lossy: false,
        }
    }

    #[test]
    fn fit_uses_the_limiting_side_and_rounds_to_at_least_one_pixel() {
        assert_eq!(fit(3000, 1500, 1920, 1920), (1920, 960));
        assert_eq!(fit(1500, 3000, 1920, 1920), (960, 1920));
        assert_eq!(fit(640, 480, 1920, 1920), (640, 480));
        assert_eq!(fit(640, 480, 800, 200), (267, 200));
        assert_eq!(fit(1, 24_000_000, 1920, 1920), (1, 1920));
    }

    #[test]
    fn fractional_resampling_preserves_coverage_without_green_fringes() {
        let input = row(
            ColorType::Rgba,
            BitDepth::Eight,
            &[255, 0, 0, 255, 0, 255, 0, 0, 0, 0, 255, 255],
        );
        let result = input
            .into_webp(2, 1, DecodeLimits::default(), || Ok(()))
            .unwrap();
        assert_eq!(result.0.image.pixels, [255, 0, 0, 170, 0, 0, 255, 170]);
    }

    #[test]
    fn expands_gray_and_quantizes_big_endian_sixteen_bit_channels_once() {
        for (color, depth, data, expected) in [
            (
                ColorType::Grayscale,
                BitDepth::Eight,
                &[32][..],
                [32, 32, 32, 255],
            ),
            (
                ColorType::GrayscaleAlpha,
                BitDepth::Sixteen,
                &[128, 0, 255, 254],
                [128, 128, 128, 254],
            ),
            (
                ColorType::Rgb,
                BitDepth::Sixteen,
                &[255, 255, 0, 0, 128, 0],
                [255, 0, 128, 255],
            ),
            (
                ColorType::Rgba,
                BitDepth::Sixteen,
                &[0, 0, 0, 0, 1, 1, 0, 1],
                [0, 0, 1, 1],
            ),
            (
                ColorType::Rgba,
                BitDepth::Eight,
                &[4, 3, 2, 0],
                [4, 3, 2, 0],
            ),
        ] {
            let result = row(color, depth, data)
                .into_webp(10, 10, DecodeLimits::default(), || Ok(()))
                .unwrap();
            assert_eq!(result.0.image.pixels, expected);
        }
    }

    #[test]
    fn verifies_the_decoded_reference_including_alpha_and_geometry() {
        let make_reference = || {
            row(
                ColorType::Rgba,
                BitDepth::Eight,
                &[255, 0, 0, 128, 0, 0, 255, 255],
            )
            .into_webp(2, 1, DecodeLimits::default(), || Ok(()))
            .unwrap()
        };
        let reference = make_reference();
        let encode = |image: &WebpImage| {
            let mut out = Vec::new();
            image.encode(&mut out, || Ok(())).unwrap();
            out
        };
        let verify = |data: &[u8]| {
            let mut file = tempfile::tempfile().unwrap();
            file.write_all(data).unwrap();
            file.rewind().unwrap();
            reference.verify(file, DecodeLimits::default(), || Ok(()))
        };
        let bytes = encode(&reference);
        let info = verify(&bytes).unwrap();
        assert_eq!(info.media_type, "image/webp");
        assert_eq!(info.bytes, bytes.len() as u64);
        assert!(info.transparent);
        assert_eq!(verify(&bytes[..bytes.len() - 1]), Err(MediaError::Corrupt));
        assert_eq!(
            verify(include_bytes!("../../../specs/fixtures/corners.png")),
            Err(MediaError::Corrupt)
        );
        let mut changed = make_reference();
        (changed.0.image.info.width, changed.0.image.info.height) = (1, 2);
        assert_eq!(verify(&encode(&changed)), Err(MediaError::Corrupt));
        (changed.0.image.info.width, changed.0.image.info.height) = (2, 1);
        changed.0.image.pixels[3] = 255;
        assert_eq!(verify(&encode(&changed)), Err(MediaError::Corrupt));
        changed.0.image.pixels[3] = 128;
        changed.0.image.pixels[0] = 0;
        assert_eq!(verify(&encode(&changed)), Err(MediaError::Corrupt));
    }

    #[test]
    fn checks_limits_and_cancellation_during_processing() {
        let input = || row(ColorType::Grayscale, BitDepth::Eight, &[0, 255]);
        let limits = DecodeLimits::default();
        for (settings, error) in [
            (
                DecodeLimits {
                    memory: SCRATCH,
                    ..limits
                },
                MediaError::MemoryLimit,
            ),
            (
                DecodeLimits {
                    pixels: 1,
                    ..limits
                },
                MediaError::PixelLimit,
            ),
        ] {
            assert_eq!(
                input().into_webp(1, 1, settings, || Ok(())).unwrap_err(),
                error
            );
        }
        let started = Cell::new(false);
        let result = input().into_webp(1, 1, limits, || {
            if started.replace(true) {
                Err(MediaError::Cancelled)
            } else {
                Ok(())
            }
        });
        assert_eq!(result.unwrap_err(), MediaError::Cancelled);
    }
}
