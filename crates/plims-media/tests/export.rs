use std::io::{Seek, Write};

use plims_media::{DecodeLimits, Encoding, ExportImage, Image, ImageInfo, MediaError, decode_file};

const CORNERS: &[u8] = include_bytes!("../../../specs/fixtures/corners.png");
const ROTATED: &[u8] = include_bytes!("../../../specs/fixtures/rotated.jpg");
const SMALL: &[u8] = include_bytes!("../../../specs/fixtures/small.png");

fn file(bytes: &[u8]) -> std::fs::File {
    let mut file = tempfile::tempfile().unwrap();
    file.write_all(bytes).unwrap();
    file.rewind().unwrap();
    file
}

fn read(bytes: &[u8]) -> Image {
    decode_file(file(bytes), DecodeLimits::default(), || Ok(())).unwrap()
}

fn prepare(bytes: &[u8], encoding: Encoding) -> Result<ExportImage, MediaError> {
    read(bytes).into_export(
        encoding,
        u32::MAX,
        u32::MAX,
        DecodeLimits::default(),
        || Ok(()),
    )
}

fn encoded(image: &ExportImage) -> Vec<u8> {
    let mut bytes = vec![];
    image.encode(&mut bytes, || Ok(()), |_| {}).unwrap();
    bytes
}

fn verify(image: &ExportImage, data: &[u8]) -> Result<ImageInfo, MediaError> {
    image.verify(file(data), DecodeLimits::default(), || Ok(()))
}

#[test]
fn webp_quality_80_uses_display_dimensions_without_the_preset_cap() {
    let export = prepare(ROTATED, Encoding::WebpLossy { quality: 80 }).unwrap();
    let data = encoded(&export);
    let output = verify(&export, &data).unwrap();
    assert_eq!((output.width, output.height), (3000, 1500));
    assert!(!output.transparent);
    assert_eq!(output.media_type, "image/webp");
    assert!(data.windows(4).any(|s| s == b"VP8 "));
    assert!(!data.windows(4).any(|s| s == b"EXIF"));
    let image = image::load_from_memory(&data).unwrap().to_rgba8();
    let source = image::load_from_memory(ROTATED).unwrap().to_rgb8();
    for (x, y) in [(20, 20), (2980, 20), (20, 1480), (2980, 1480)] {
        let expected = source.get_pixel(y, 2999 - x).0;
        for (c, e) in image.get_pixel(x, y).0.into_iter().zip(expected) {
            assert!(c.abs_diff(e) <= 16, "{x},{y}: {c} vs {e}");
        }
    }
}

#[test]
fn webp_and_png_keep_exact_alpha_including_tiny_odd_widths() {
    let original = read(CORNERS);
    for encoding in [
        Encoding::Png,
        Encoding::Webp,
        Encoding::WebpLossy { quality: 80 },
    ] {
        let export = prepare(CORNERS, encoding).unwrap();
        let data = encoded(&export);
        let info = verify(&export, &data).unwrap();
        assert_eq!((info.width, info.height), (3, 2));
        assert!(info.transparent);
        let decoded = read(&data);
        assert_eq!(decoded.info, info);
        if encoding != (Encoding::WebpLossy { quality: 80 }) {
            assert!(original.same_pixels(&decoded));
        }
        let png = prepare(&data, Encoding::Png).unwrap();
        assert!(decoded.same_pixels(&read(&encoded(&png))));
        assert_eq!(
            verify(&export, &data[..data.len() - 1]),
            Err(MediaError::Corrupt)
        );
    }
}

#[test]
fn jpeg_needs_a_matte_and_composites_it_before_encoding() {
    let jpeg = |matte| Encoding::Jpeg {
        quality: 100,
        matte,
    };
    assert_eq!(
        prepare(CORNERS, jpeg(None)).unwrap_err(),
        MediaError::BackgroundRequired
    );
    let export = prepare(SMALL, jpeg(Some([255; 3]))).unwrap();
    let data = encoded(&export);
    let info = verify(&export, &data).unwrap();
    assert_eq!(info.media_type, "image/jpeg");
    assert!(!info.transparent);
    let image = image::load_from_memory(&data).unwrap().to_rgb8();
    for (x, y, expected) in [
        (320, 240, [255; 3]),
        (480, 120, [127, 255, 127]),
        (160, 360, [191, 191, 255]),
    ] {
        for (c, e) in image.get_pixel(x, y).0.into_iter().zip(expected) {
            assert!(c.abs_diff(e) <= 4, "{x},{y}: {c} vs {e}");
        }
    }
    assert!(prepare(&data, jpeg(None)).is_ok());
}

#[test]
fn rejects_mismatched_staged_files_and_checks_cancellation() {
    let lossless = prepare(CORNERS, Encoding::Webp).unwrap();
    let lossy = prepare(CORNERS, Encoding::WebpLossy { quality: 80 }).unwrap();
    for (expected, other) in [(&lossless, &lossy), (&lossy, &lossless)] {
        assert_eq!(verify(expected, &encoded(other)), Err(MediaError::Corrupt));
        assert_eq!(verify(expected, CORNERS), Err(MediaError::Corrupt));
        assert_eq!(
            expected.encode(Vec::new(), || Err(MediaError::Cancelled), |_| {}),
            Err(MediaError::Cancelled)
        );
    }
    let mut bytes = encoded(&lossy);
    // Pad the canvas without changing the VP8 bitstream size.
    bytes[24] += 1;
    assert_eq!(verify(&lossy, &bytes), Err(MediaError::Corrupt));
    let mut wrong_canvas = encoded(&prepare(&profiled_png(b"RGB "), Encoding::Webp).unwrap());
    assert_eq!(&wrong_canvas[12..16], b"VP8X");
    wrong_canvas[24] += 1;
    assert_eq!(
        decode_file(file(&wrong_canvas), DecodeLimits::default(), || Ok(())).unwrap_err(),
        MediaError::Corrupt
    );
    let mut animated = encoded(&lossless);
    animated.extend_from_slice(b"ANIM\x06\0\0\0\0\0\0\0\0\0");
    let len = (animated.len() as u32 - 8).to_le_bytes();
    animated[4..8].copy_from_slice(&len);
    assert_eq!(verify(&lossless, &animated), Err(MediaError::Unsupported));
}

#[test]
fn validates_lossy_quality_and_keeps_lossless_samples() {
    for q in [0, 1, 100, 101] {
        for encoding in [
            Encoding::Jpeg {
                quality: q,
                matte: Some([0; 3]),
            },
            Encoding::WebpLossy { quality: q },
        ] {
            let result = prepare(CORNERS, encoding);
            if !(1..=100).contains(&q) {
                assert_eq!(result.unwrap_err(), MediaError::InvalidInput);
            } else {
                let export = result.unwrap();
                verify(&export, &encoded(&export)).unwrap();
            }
        }
    }
    let original = read(SMALL);
    let image = original
        .into_export(
            Encoding::Png,
            u32::MAX,
            240,
            DecodeLimits::default(),
            || Ok(()),
        )
        .unwrap();
    let info = verify(&image, &encoded(&image)).unwrap();
    assert_eq!((info.width, info.height), (320, 240));
}

#[test]
fn preserves_16_bit_png_and_refuses_implicit_precision_loss() {
    let mut data = vec![];
    let mut encoder = png::Encoder::new(&mut data, 2, 1);
    encoder.set_depth(png::BitDepth::Sixteen);
    encoder.set_color(png::ColorType::Grayscale);
    let mut writer = encoder.write_header().unwrap();
    writer.write_image_data(&[1, 2, 3, 4]).unwrap();
    writer.finish().unwrap();
    let original = prepare(&data, Encoding::Png).unwrap();
    verify(&original, &encoded(&original)).unwrap();
    assert!(read(&data).same_pixels(&read(&encoded(&original))));
    assert_eq!(
        prepare(&data, Encoding::Webp).unwrap_err(),
        MediaError::UnsupportedColor
    );
    assert_eq!(
        read(&data)
            .into_export(Encoding::Png, 1, 1, DecodeLimits::default(), || Ok(()))
            .unwrap_err(),
        MediaError::UnsupportedColor
    );
}

fn profiled_png(space: &[u8; 4]) -> Vec<u8> {
    // A deterministic ICC header suffices for testing binary transport. No
    // profile transform is performed and no host color profile is embedded.
    let mut profile = vec![0; 132];
    profile[..4].copy_from_slice(&132u32.to_be_bytes());
    profile[16..20].copy_from_slice(space);
    profile[36..40].copy_from_slice(b"acsp");
    let mut info = png::Info::with_size(3, 2);
    info.color_type = png::ColorType::Rgba;
    info.icc_profile = Some(profile.into());
    info.exif_metadata = Some(b"location-only-fixture".as_slice().into());
    let mut bytes = vec![];
    let mut writer = png::Encoder::with_info(&mut bytes, info)
        .unwrap()
        .write_header()
        .unwrap();
    writer
        .write_image_data(include_bytes!("../../../specs/fixtures/corners.rgba"))
        .unwrap();
    writer.finish().unwrap();
    bytes
}

#[test]
fn profiles_are_retained_across_formats_while_exif_is_removed() {
    let source = profiled_png(b"RGB ");
    let reference = read(&source);
    assert!(!reference.same_pixels(&read(CORNERS)));
    for encoding in [
        Encoding::Png,
        Encoding::Webp,
        Encoding::WebpLossy { quality: 80 },
        Encoding::Jpeg {
            quality: 80,
            matte: Some([255; 3]),
        },
    ] {
        let export = prepare(&source, encoding).unwrap();
        let data = encoded(&export);
        assert!(verify(&export, &data).is_ok(), "{encoding:?}");
        assert!(!data.windows(8).any(|s| s == b"location"));
        let unprofiled = encoded(&prepare(CORNERS, encoding).unwrap());
        assert_eq!(verify(&export, &unprofiled), Err(MediaError::Corrupt));
    }
    assert_eq!(
        decode_file(
            file(&profiled_png(b"CMYK")),
            DecodeLimits::default(),
            || Ok(())
        )
        .unwrap_err(),
        MediaError::UnsupportedColor
    );
}

#[test]
fn oversized_webp_budget_and_legacy_geometry_guard_are_independent() {
    let image = prepare(CORNERS, Encoding::Webp).unwrap();
    let data = encoded(&image);
    for (limits, expected) in [
        (
            DecodeLimits {
                pixels: 5,
                ..DecodeLimits::default()
            },
            MediaError::PixelLimit,
        ),
        (
            DecodeLimits {
                memory: 16 * 1024 * 1024 + data.len(),
                ..DecodeLimits::default()
            },
            MediaError::MemoryLimit,
        ),
    ] {
        assert_eq!(
            decode_file(file(&data), limits, || Ok(())).unwrap_err(),
            expected
        );
    }
    assert_eq!(
        read(CORNERS)
            .into_webp(1921, 1920, DecodeLimits::default(), || Ok(()))
            .unwrap_err(),
        MediaError::InvalidInput
    );
}

#[test]
fn webp_orientation_is_applied_once() {
    let mut data = vec![];
    let mut writer = image_webp::WebPEncoder::new(&mut data);
    // EXIF orientation 6. WebP stores TIFF with or without the EXIF prefix.
    writer.set_exif_metadata(vec![
        b'E', b'x', b'i', b'f', 0, 0, b'I', b'I', 42, 0, 8, 0, 0, 0, 1, 0, 0x12, 1, 3, 0, 1, 0, 0,
        0, 6, 0, 0, 0, 0, 0, 0, 0,
    ]);
    writer
        .encode(
            include_bytes!("../../../specs/fixtures/corners.rgba"),
            3,
            2,
            image_webp::ColorType::Rgba8,
        )
        .unwrap();
    let source = read(&data);
    assert_eq!((source.info.width, source.info.height), (2, 3));
    let image = prepare(&data, Encoding::Webp).unwrap();
    let exported = encoded(&image);
    assert!(read(&exported).same_pixels(&source));
    assert!(!exported.windows(4).any(|s| s == b"EXIF"));
}

#[test]
fn jpeg_mpf_and_gain_maps_are_never_flattened_silently() {
    for app2 in [
        b"MPF\0extra-picture".as_slice(),
        b"urn:iso:std:iso:ts:21496:-1\0\0\0\0\0",
    ] {
        let mut bytes = vec![0xff, 0xd8, 0xff, 0xe2];
        bytes.extend_from_slice(&((app2.len() + 2) as u16).to_be_bytes());
        bytes.extend_from_slice(app2);
        bytes.extend_from_slice(&ROTATED[2..]);
        assert_eq!(
            decode_file(file(&bytes), DecodeLimits::default(), || Ok(())).unwrap_err(),
            MediaError::UnsupportedColor
        );
    }
}

#[test]
fn a_48_megapixel_header_is_refused_before_any_pixel_read() {
    let mut header = vec![];
    drop(
        png::Encoder::new(&mut header, 8000, 6000)
            .write_header()
            .unwrap(),
    );
    assert_eq!(
        decode_file(file(&header), DecodeLimits::default(), || Ok(())).unwrap_err(),
        MediaError::PixelLimit
    );
}
