//! Still-image capability discovery and validated one-off exports.
//! Read and write support are independent. Only linked adapters belong here.
mod adaptive;
pub(crate) use adaptive::Compression;

use crate::catalog::{Format, RecipeError};
use plims_media::{Encoding, ImageInfo};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ImageCapability {
    pub format: Format,
    pub media_type: &'static str,
    pub extension: &'static str,
    pub read: bool,
    pub write: bool,
    pub alpha: bool,
    pub lossless: bool,
    pub quality: bool,
    pub animation: bool,
    pub rgb_icc: bool,
}

pub const IMAGE_CODECS: &[ImageCapability] = &[
    ImageCapability {
        format: Format::Png,
        media_type: "image/png",
        extension: "png",
        read: true,
        write: true,
        alpha: true,
        lossless: true,
        quality: false,
        animation: false,
        rgb_icc: true,
    },
    ImageCapability {
        format: Format::Jpeg,
        media_type: "image/jpeg",
        extension: "jpg",
        read: true,
        write: true,
        alpha: false,
        lossless: false,
        quality: true,
        animation: false,
        rgb_icc: true,
    },
    ImageCapability {
        format: Format::Webp,
        media_type: "image/webp",
        extension: "webp",
        read: true,
        write: true,
        alpha: true,
        lossless: true,
        quality: true,
        animation: false,
        rgb_icc: true,
    },
];

pub fn codec(format: Format) -> Option<&'static ImageCapability> {
    IMAGE_CODECS.iter().find(|c| c.format == format)
}

pub fn by_type(media_type: &str) -> Option<&'static ImageCapability> {
    IMAGE_CODECS.iter().find(|c| c.media_type == media_type)
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ExportOperation {
    Optimize,
    Convert,
    Resize,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Background {
    White,
    Black,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MetadataPolicy {
    StripExif,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Geometry {
    Original,
    Width { pixels: u32 },
    Height { pixels: u32 },
    LongEdge { pixels: u32 },
    Percent { percent: u8 },
    Fit { width: u32, height: u32 },
    Crop { width: u32, height: u32 },
}

impl Geometry {
    fn valid(self) -> bool {
        match self {
            Self::Original => true,
            Self::Width { pixels } | Self::Height { pixels } | Self::LongEdge { pixels } => {
                pixels > 0
            }
            Self::Percent { percent } => (1..=100).contains(&percent),
            Self::Fit { width, height } | Self::Crop { width, height } => width > 0 && height > 0,
        }
    }

    pub(crate) fn bounds(self, source: ImageInfo) -> (u32, u32) {
        match self {
            Self::Original | Self::Crop { .. } => (u32::MAX, u32::MAX),
            Self::Width { pixels } => (pixels, u32::MAX),
            Self::Height { pixels } => (u32::MAX, pixels),
            Self::LongEdge { pixels } => (pixels, pixels),
            Self::Fit { width, height } => (width, height),
            Self::Percent { percent } => {
                // Round one dimension. The area filter derives the other
                // proportionally, including when a short side rounds to one.
                let side = u64::from(source.width.max(source.height));
                let pixels = ((side * u64::from(percent) + 50) / 100).max(1) as u32;
                (pixels, pixels)
            }
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ImageExport {
    pub operation: ExportOperation,
    pub target: Option<Format>,
    pub geometry: Geometry,
    pub quality: Option<u8>,
    pub background: Option<Background>,
    pub metadata: MetadataPolicy,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fit: Option<crate::fit::SizeLimit>,
    #[serde(default)]
    pub adaptive: bool,
}

impl ImageExport {
    pub(crate) fn validate(
        self,
        inputs: &[Format],
        codecs: &[ImageCapability],
    ) -> Result<(), RecipeError> {
        if inputs.is_empty()
            || inputs
                .iter()
                .any(|f| !codecs.iter().any(|c| c.read && c.format == *f))
        {
            return Err(RecipeError::Unavailable);
        }
        if self.fit.is_some_and(|limit| limit.bytes == 0)
            || !self.geometry.valid()
            || (self.operation == ExportOperation::Resize) != (self.geometry != Geometry::Original)
        {
            return Err(RecipeError::InvalidExport);
        }
        if self.operation == ExportOperation::Optimize {
            if self.target.is_some()
                || self.quality.is_some_and(|q| !(1..=100).contains(&q))
                || self.background.is_some()
            {
                return Err(RecipeError::InvalidExport);
            }
            if inputs
                .iter()
                .any(|f| !codecs.iter().any(|c| c.write && c.format == *f))
            {
                return Err(RecipeError::Unavailable);
            }
            return Ok(());
        }
        let target = self.target.ok_or(RecipeError::InvalidExport)?;
        let capability = codecs
            .iter()
            .find(|c| c.format == target && c.write)
            .ok_or(RecipeError::Unavailable)?;
        if self.background.is_some() && capability.alpha {
            return Err(RecipeError::InvalidExport);
        }
        match self.quality {
            None if capability.lossless => Ok(()),
            Some(1..=100) if capability.quality => Ok(()),
            _ => Err(RecipeError::InvalidExport),
        }
    }

    pub(crate) fn encoding(self, source: Format) -> Encoding {
        // Optimize defaults to lossless except for JPEG. Explicit quality
        // applies only to codecs offering lossy encoding. PNG stays lossless.
        match self.target.unwrap_or(source) {
            Format::Png => Encoding::Png,
            Format::Jpeg => Encoding::Jpeg {
                quality: self.quality.unwrap_or(82),
                matte: self.background.map(|bg| match bg {
                    Background::White => [255; 3],
                    Background::Black => [0; 3],
                }),
            },
            Format::Webp => self
                .quality
                .map_or(Encoding::Webp, |quality| Encoding::WebpLossy { quality }),
            Format::Mp4 | Format::Mov => {
                unreachable!("only validated image formats reach an encoder")
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_time_strong_optimization_uses_lossy_quality_only_where_supported() {
        let options = ImageExport {
            operation: ExportOperation::Optimize,
            target: None,
            geometry: Geometry::Original,
            quality: Some(60),
            background: None,
            metadata: MetadataPolicy::StripExif,
            fit: None,
            adaptive: false,
        };
        let inputs = &[Format::Png, Format::Jpeg, Format::Webp];
        assert_eq!(options.validate(inputs, IMAGE_CODECS), Ok(()));
        assert_eq!(options.encoding(Format::Png), Encoding::Png);
        assert_eq!(
            options.encoding(Format::Jpeg),
            Encoding::Jpeg {
                quality: 60,
                matte: None
            }
        );
        assert_eq!(
            options.encoding(Format::Webp),
            Encoding::WebpLossy { quality: 60 }
        );
        for quality in [Some(0), Some(101)] {
            let invalid = ImageExport { quality, ..options };
            assert_eq!(
                invalid.validate(inputs, IMAGE_CODECS),
                Err(RecipeError::InvalidExport)
            );
        }
    }

    #[test]
    fn decoder_and_encoder_are_independent_requirements() {
        let options = ImageExport {
            operation: ExportOperation::Convert,
            target: Some(Format::Webp),
            geometry: Geometry::Original,
            quality: Some(80),
            background: None,
            metadata: MetadataPolicy::StripExif,
            fit: None,
            adaptive: false,
        };
        let mut codecs = IMAGE_CODECS.to_vec();
        let png = codecs.iter_mut().find(|c| c.format == Format::Png).unwrap();
        png.write = false;
        let webp = codecs
            .iter_mut()
            .find(|c| c.format == Format::Webp)
            .unwrap();
        webp.read = false;
        let check = |codecs: &[ImageCapability]| options.validate(&[Format::Png], codecs);
        assert!(check(&codecs).is_ok());
        assert_eq!(
            options.validate(&[Format::Webp], &codecs),
            Err(RecipeError::Unavailable)
        );
        codecs
            .iter_mut()
            .find(|c| c.format == Format::Webp)
            .unwrap()
            .write = false;
        assert_eq!(check(&codecs), Err(RecipeError::Unavailable));
        for invalid in [
            ImageExport {
                quality: Some(0),
                ..options
            },
            ImageExport {
                quality: Some(101),
                ..options
            },
            ImageExport {
                target: Some(Format::Png),
                ..options
            },
            ImageExport {
                target: Some(Format::Jpeg),
                quality: None,
                ..options
            },
            ImageExport {
                background: Some(Background::White),
                ..options
            },
            ImageExport {
                operation: ExportOperation::Resize,
                geometry: Geometry::Percent { percent: 101 },
                ..options
            },
            ImageExport {
                operation: ExportOperation::Resize,
                geometry: Geometry::Fit {
                    width: 0,
                    height: 7,
                },
                ..options
            },
            ImageExport {
                operation: ExportOperation::Optimize,
                ..options
            },
        ] {
            assert_eq!(
                invalid.validate(&[Format::Png], IMAGE_CODECS),
                Err(RecipeError::InvalidExport)
            );
        }
    }
}
