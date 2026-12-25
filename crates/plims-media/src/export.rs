//! Typed still-image exports. Retain the transformed pixels until the staged
//! bytes have been decoded independently and compared with this reference.

use std::{fs::File, io::Write};

use image::{ExtendedColorType, ImageEncoder, codecs::jpeg::JpegEncoder};
use png::{BitDepth, ColorType};

use super::{DecodeLimits, Image, ImageInfo, MediaError, SCRATCH, decode_file};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Encoding {
    Png,
    Jpeg { quality: u8, matte: Option<[u8; 3]> },
    Webp,
    WebpLossy { quality: u8 },
}

impl Encoding {
    fn quality(self) -> Option<u8> {
        match self {
            Self::Jpeg { quality, .. } | Self::WebpLossy { quality } => Some(quality),
            Self::Png | Self::Webp => None,
        }
    }

    fn media_type(self) -> &'static str {
        match self {
            Self::Png => "image/png",
            Self::Jpeg { .. } => "image/jpeg",
            Self::Webp | Self::WebpLossy { .. } => "image/webp",
        }
    }
}

#[derive(Debug)]
pub struct ExportImage {
    pub(super) image: Image,
    pub(super) encoding: Encoding,
}

impl Image {
    /// Crop the oriented image in native sample space. Trim an extra pixel
    /// at the trailing edge when centering an odd difference. Never upscale.
    pub fn center_crop(
        mut self,
        width: u32,
        height: u32,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<Self, MediaError> {
        let (w, h) = (self.info.width, self.info.height);
        if !(1..=w).contains(&width) || !(1..=h).contains(&height) {
            return Err(MediaError::InvalidCrop);
        }
        let stride = self.color.samples() * (self.depth as usize / 8);
        let x = ((w - width) / 2) as usize;
        let y = ((h - height) / 2) as usize;
        let row = width as usize * stride;
        // The destination is always at or before the corresponding source.
        for i in 0..height as usize {
            check()?;
            let start = ((y + i) * w as usize + x) * stride;
            self.pixels.copy_within(start..start + row, i * row);
        }
        self.pixels.truncate(row * height as usize);
        self.pixels.shrink_to_fit();
        self.info.width = width;
        self.info.height = height;
        self.info.transparent = super::has_transparency(self.color, self.depth, &self.pixels);
        check()?;
        Ok(self)
    }

    /// Fit within a box without upscaling. Use u32::MAX for an unconstrained
    /// axis. Only Web ready has a fixed 1920-pixel bound.
    pub fn into_export(
        self,
        encoding: Encoding,
        max_width: u32,
        max_height: u32,
        limits: DecodeLimits,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<ExportImage, MediaError> {
        check()?;
        if max_width == 0
            || max_height == 0
            || encoding.quality().is_some_and(|q| !(1..=100).contains(&q))
        {
            return Err(MediaError::InvalidInput);
        }
        if u64::from(self.info.width) * u64::from(self.info.height) > limits.pixels {
            return Err(MediaError::PixelLimit);
        }
        if self.info.transparent && matches!(encoding, Encoding::Jpeg { matte: None, .. }) {
            return Err(MediaError::BackgroundRequired);
        }
        let resizing = self.info.width > max_width || self.info.height > max_height;
        // The current area filter produces 8-bit channels. A native-size PNG
        // can keep the original 16-bit samples without using that filter.
        let mut image = if encoding == Encoding::Png && !resizing {
            self
        } else {
            if self.depth == BitDepth::Sixteen {
                return Err(MediaError::UnsupportedColor);
            }
            self.fit_rgba(encoding, max_width, max_height, limits, &check)?
        };
        let largest_axis = image.info.width.max(image.info.height);
        let max_side = match encoding {
            Encoding::Jpeg { .. } => u32::from(u16::MAX),
            Encoding::WebpLossy { .. } => 16383,
            Encoding::Webp => 16384,
            Encoding::Png => u32::MAX,
        };
        if largest_axis > max_side {
            return Err(MediaError::PixelLimit);
        }
        // Preflight the native PNG branch too, including a second copy for
        // lossless verification. Recheck the staged file against actual bytes.
        if image
            .pixel_bytes()
            .saturating_mul(2)
            .saturating_add(SCRATCH)
            > limits.memory
        {
            return Err(MediaError::MemoryLimit);
        }
        if let Encoding::Jpeg { matte, .. } = encoding {
            image.composite(matte.unwrap_or_default(), &check)?;
        } else if matches!(encoding, Encoding::WebpLossy { .. }) && !image.info.transparent {
            image.composite([0; 3], &check)?;
        }
        check()?;
        Ok(ExportImage { image, encoding })
    }

    fn composite(
        &mut self,
        matte: [u8; 3],
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<(), MediaError> {
        // Compact RGBA to RGB in place. The source index always advances
        // faster than the write index. Blend straight alpha with rounding.
        for i in 0..self.pixels.len() / 4 {
            if i % 16384 == 0 {
                check()?;
            }
            let a = u16::from(self.pixels[4 * i + 3]);
            for (c, background) in matte.iter().enumerate() {
                let v = u16::from(self.pixels[4 * i + c]);
                self.pixels[3 * i + c] =
                    ((v * a + u16::from(*background) * (255 - a) + 127) / 255) as u8;
            }
        }
        self.pixels.truncate(self.pixels.len() / 4 * 3);
        self.color = ColorType::Rgb;
        self.info.transparent = false;
        Ok(())
    }
}

impl ExportImage {
    /// Change only the encoder parameter. Every trial sees the same oriented,
    /// resized and composited samples, never a previously compressed result.
    pub fn set_quality(&mut self, value: u8) -> Result<(), MediaError> {
        if !(1..=100).contains(&value) {
            return Err(MediaError::InvalidInput);
        }
        match &mut self.encoding {
            Encoding::Jpeg { quality, .. } | Encoding::WebpLossy { quality } => *quality = value,
            _ => return Err(MediaError::InvalidInput),
        }
        Ok(())
    }

    pub fn quality(&self) -> Option<u8> {
        self.encoding.quality()
    }

    pub fn height(&self) -> u32 {
        self.image.info.height
    }

    pub fn encode(
        &self,
        destination: impl Write,
        check: impl Fn() -> Result<(), MediaError>,
        progress: impl FnMut(u32),
    ) -> Result<(), MediaError> {
        check()?;
        let image = &self.image;
        let (w, h) = (image.info.width, image.info.height);
        match self.encoding {
            Encoding::Png => image.encode(destination, &check, progress)?,
            Encoding::Jpeg { quality, .. } => {
                let mut writer = JpegEncoder::new_with_quality(destination, quality);
                if let Some(icc) = &image.icc {
                    writer
                        .set_icc_profile(icc.clone())
                        .map_err(|_| MediaError::UnsupportedColor)?;
                }
                writer
                    .encode(&image.pixels, w, h, ExtendedColorType::Rgb8)
                    .map_err(|_| MediaError::Encode)?;
            }
            Encoding::WebpLossy { quality } => {
                super::webp_encode::lossy(image, quality, destination, &check)?
            }
            Encoding::Webp => {
                let mut writer = image_webp::WebPEncoder::new(destination);
                if let Some(icc) = &image.icc {
                    writer.set_icc_profile(icc.clone());
                }
                writer
                    .encode(&image.pixels, w, h, image_webp::ColorType::Rgba8)
                    .map_err(|_| MediaError::Encode)?;
            }
        }
        check()
    }

    pub fn verify(
        &self,
        file: File,
        mut limits: DecodeLimits,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<ImageInfo, MediaError> {
        let reference = &self.image;
        limits.memory = limits.memory.saturating_sub(reference.pixels.capacity());
        let candidate = decode_file(file, limits, &check)?;
        if candidate.info.media_type != self.encoding.media_type()
            || candidate.lossy != self.encoding.quality().is_some()
            || candidate.info.width != reference.info.width
            || candidate.info.height != reference.info.height
            || candidate.icc != reference.icc
            || candidate.color != reference.color
            || candidate.depth != reference.depth
        {
            return Err(MediaError::Corrupt);
        }
        if let Some(quality) = self.encoding.quality() {
            self.compare_lossy(&candidate, quality, &check)?;
        } else if !reference.same_pixels(&candidate) {
            return Err(MediaError::Corrupt);
        }
        check()?;
        Ok(candidate.info)
    }

    fn compare_lossy(
        &self,
        candidate: &Image,
        quality: u8,
        check: impl Fn() -> Result<(), MediaError>,
    ) -> Result<(), MediaError> {
        // Chroma subsampling can change individual RGB channels sharply at
        // edges. Bound mean absolute luma error instead, and check opacity
        // exactly. Ignore RGB where the reference is completely transparent.
        let stride = self.image.color.samples();
        let luma = |p: &[u8]| {
            (77 * u32::from(p[0]) + 150 * u32::from(p[1]) + 29 * u32::from(p[2]) + 128) >> 8
        };
        let mut error = 0u64;
        let mut visible = 0u64;
        for (i, (a, b)) in self
            .image
            .pixels
            .chunks_exact(stride)
            .zip(candidate.pixels.chunks_exact(stride))
            .enumerate()
        {
            if i % 16384 == 0 {
                check()?;
            }
            if stride == 4 {
                if a[3] != b[3] {
                    return Err(MediaError::Corrupt);
                }
                if a[3] == 0 {
                    continue;
                }
            }
            error += u64::from(luma(a).abs_diff(luma(b)));
            visible += 1;
        }
        // From 78 levels at quality 1 to 12 at quality 100 (8-bit luma).
        let tolerance = 78 - u64::from(quality) * 2 / 3;
        if error > visible * tolerance {
            return Err(MediaError::Corrupt);
        }
        Ok(())
    }
}
