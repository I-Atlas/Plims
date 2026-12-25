use super::{Format, ImageExport};
use plims_media::{Image, ImageContent};

#[derive(Clone, Copy)]
pub(crate) struct Compression {
    pub options: ImageExport,
    pub reason: Option<&'static str>,
    pub lossless_first: Option<&'static str>,
}

impl ImageExport {
    /// Resolve quality once from the original, before any resize or fit trials.
    /// Keep the requested container, alpha policy, geometry and limit intact.
    pub(crate) fn adapted(mut self, image: &Image, source: Format) -> Compression {
        if !self.adaptive {
            return Compression {
                options: self,
                reason: None,
                lossless_first: None,
            };
        }
        let content = image.content();
        let (quality, lossy_reason, lossless_reason) = match content {
            ImageContent::Photo => (
                82,
                "Photo · start at quality 82",
                "Photo · keep lossless settings",
            ),
            ImageContent::Illustration => (
                90,
                "Illustration · start at quality 90",
                "Illustration · lossless for flat colors",
            ),
            ImageContent::TransparentGraphic => (
                90,
                "Transparent graphic · start at quality 90",
                "Transparent graphic · lossless for clean edges",
            ),
            ImageContent::Text => (
                94,
                "Text · start at quality 94",
                "Text · lossless for fine strokes",
            ),
            ImageContent::Screenshot => (
                94,
                "UI screenshot · start at quality 94",
                "UI screenshot · lossless for sharp details",
            ),
        };
        let format = self.target.unwrap_or(source);
        let prefer_lossless = format == Format::Webp && content != ImageContent::Photo;
        let lossless = format == Format::Png
            || (format == Format::Webp && self.quality.is_none())
            || (prefer_lossless && self.fit.is_none());
        // A lossy pass often makes a flat graphic both larger and less
        // faithful. Try lossless first when a limit permits either encoding.
        self.quality = (!lossless).then_some(quality);
        Compression {
            options: self,
            reason: Some(if lossless {
                lossless_reason
            } else {
                lossy_reason
            }),
            lossless_first: (prefer_lossless && !lossless).then_some(lossless_reason),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fit::SizeLimit;
    use crate::images::{Background, ExportOperation, Geometry, MetadataPolicy};
    use ImageContent::*;
    use image::{ImageFormat, Rgba, RgbaImage};
    use plims_media::{DecodeLimits, Encoding, MediaError, decode};

    const REQUEST: ImageExport = ImageExport {
        operation: ExportOperation::Convert,
        target: Some(Format::Webp),
        geometry: Geometry::Original,
        quality: Some(82),
        background: None,
        metadata: MetadataPolicy::StripExif,
        fit: None,
        adaptive: true,
    };

    // Encode and decode synthetic pixels so the analysis sees the same
    // normalized samples and transparency flag as a real image job.
    fn fixture(kind: ImageContent) -> (Image, RgbaImage) {
        let pixels = RgbaImage::from_fn(512, 256, |x, y| {
            let glyph = x % 14 < 9 && y % 22 < 15 && (x % 14 < 2 || (y % 22) % 7 < 2);
            let grain = (x * 29 + y * 17) % 19;
            Rgba(match kind {
                Photo => [
                    (x * 2 / 5 + grain) as u8,
                    (y * 4 / 5 + grain) as u8,
                    ((x + y) / 4 + grain) as u8,
                    255,
                ],
                Illustration if x < 128 || y > 180 => [70, 190, 245, 255],
                Illustration => [230, 90, 10, 255],
                TransparentGraphic if (x, y) == (511, 255) => [50, 180, 90, 127],
                Screenshot if x < 96 => [75, 120, 240, 255],
                _ if glyph => [16, 16, 16, 255],
                _ => [250, 250, 250, 255],
            })
        });
        let mut file = tempfile::NamedTempFile::new().unwrap();
        pixels.write_to(&mut file, ImageFormat::WebP).unwrap();
        let image = decode(file.path(), DecodeLimits::default(), || Ok(())).unwrap();
        (image, pixels)
    }

    #[test]
    fn local_heuristics_keep_text_color_and_transparency_exact() {
        for (kind, label) in [
            (Text, "Text"),
            (Screenshot, "UI screenshot"),
            (Illustration, "Illustration"),
            (TransparentGraphic, "Transparent graphic"),
        ] {
            let (image, pixels) = fixture(kind);
            assert_eq!(image.content(), kind);
            let Compression {
                options, reason, ..
            } = REQUEST.adapted(&image, Format::Webp);
            let reason = reason.unwrap();
            assert!(reason.starts_with(label) && reason.contains("lossless"));
            let encoding = options.encoding(Format::Webp);
            assert_eq!(encoding, Encoding::Webp);
            let export = image
                .into_export(encoding, 512, 256, DecodeLimits::default(), || Ok(()))
                .unwrap();
            let mut saved = Vec::new();
            export.encode(&mut saved, || Ok(()), |_| {}).unwrap();
            let decoded = image::load_from_memory_with_format(&saved, ImageFormat::WebP).unwrap();
            assert_eq!(decoded.to_rgba8(), pixels);
        }
    }

    #[test]
    fn photo_quality_preserves_lossless_and_manual_overrides() {
        let (image, _) = fixture(Photo);
        let Compression {
            options, reason, ..
        } = REQUEST.adapted(&image, Format::Webp);
        let reason = reason.unwrap();
        assert_eq!(
            options.encoding(Format::Webp),
            Encoding::WebpLossy { quality: 82 }
        );
        assert!(reason.contains("Photo") && reason.contains("82"));
        let lossless = ImageExport {
            quality: None,
            ..REQUEST
        };
        assert_eq!(lossless.adapted(&image, Format::Webp).options, lossless);
        let manual = ImageExport {
            quality: Some(60),
            adaptive: false,
            ..REQUEST
        };
        assert_eq!(manual.adapted(&image, Format::Webp).options, manual);
    }

    #[test]
    fn adaptive_fit_respects_the_requested_format_geometry_matte_and_byte_limit() {
        let (image, _) = fixture(TransparentGraphic);
        let fit = ImageExport {
            operation: ExportOperation::Resize,
            geometry: Geometry::Width { pixels: 120 },
            fit: Some(SizeLimit {
                bytes: 200_000,
                allow_resize: false,
            }),
            ..REQUEST
        };
        let choice = fit.adapted(&image, Format::Webp);
        assert!(choice.lossless_first.is_some());
        let resolved = choice.options;
        assert_eq!(
            resolved,
            ImageExport {
                quality: Some(90),
                ..fit
            }
        );
        for target in [Format::Webp, Format::Png] {
            let fixed = ImageExport {
                target: Some(target),
                quality: None,
                ..fit
            };
            assert_eq!(fixed.adapted(&image, Format::Webp).options, fixed);
        }
        let jpeg = ImageExport {
            target: Some(Format::Jpeg),
            ..fit
        };
        let opaque = jpeg.adapted(&image, Format::Webp).options;
        let white = ImageExport {
            background: Some(Background::White),
            ..jpeg
        };
        assert_eq!(
            white
                .adapted(&image, Format::Webp)
                .options
                .encoding(Format::Webp),
            Encoding::Jpeg {
                quality: 90,
                matte: Some([255; 3])
            }
        );
        assert_eq!(
            image
                .into_export(
                    opaque.encoding(Format::Webp),
                    120,
                    120,
                    DecodeLimits::default(),
                    || Ok(())
                )
                .unwrap_err(),
            MediaError::BackgroundRequired
        );
    }
}
