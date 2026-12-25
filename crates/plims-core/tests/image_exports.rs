use std::fs;
use std::io::Cursor;
use std::path::{Path, PathBuf};

use image::{DynamicImage, ImageDecoder, ImageFormat, codecs::webp::WebPDecoder};
use plims_core::catalog::{Catalog, Format, Selection};
use plims_core::images::{Background, ExportOperation, Geometry, ImageExport, MetadataPolicy};
use plims_core::jobs::{Engine, Limits, Origin, Outcome, Report};
use plims_core::output::{Destination, OutputError, SizeChange};
use plims_core::{ImageInfo, MediaError};
use tempfile::tempdir;

const EXPORT: Selection<'static> = Selection::Id("image-export");

fn fixture(directory: &Path, name: &str) -> PathBuf {
    let path = directory.join(name);
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../specs/fixtures");
    fs::copy(fixtures.join(name), &path).unwrap();
    path
}

fn run(source: &Path, origin: Origin, options: ImageExport) -> Outcome {
    let original = fs::read(source).unwrap();
    let state = tempdir().unwrap();
    let engine = Engine::new(Limits::default(), state.path().into()).unwrap();
    let catalog = Catalog::image_export(options);
    let plan = catalog.resolve(EXPORT).unwrap();
    let report = engine
        .submit(
            origin,
            vec![source.into()],
            &catalog,
            EXPORT,
            Destination::Sibling,
        )
        .unwrap()
        .wait();
    assert_eq!(report.origin, origin);
    assert_eq!(report.plan, plan);
    assert_eq!(report.progress(), (1, 1));
    assert_eq!(fs::read(source).unwrap(), original);
    assert_eq!(fs::read_dir(state.path()).unwrap().count(), 0);
    let item = report.items.into_iter().next().unwrap();
    assert_eq!(item.source, source);
    assert_eq!(item.info.unwrap().bytes, original.len() as u64);
    let outcome = item.outcome.unwrap();
    if let Outcome::Published { info, change, .. } = &outcome {
        assert_eq!(
            *change,
            SizeChange::measure(original.len() as u64, info.bytes)
        );
    }
    outcome
}

fn published(outcome: Outcome, expected: &Path) -> (ImageInfo, Vec<u8>) {
    let Outcome::Published { path, info, .. } = outcome else {
        panic!("expected {expected:?}, got {outcome:?}");
    };
    assert_eq!(path, expected.canonicalize().unwrap());
    let bytes = fs::read(path).unwrap();
    assert_eq!(info.bytes, bytes.len() as u64);
    (info, bytes)
}

#[test]
fn lossy_webp_applies_orientation_once_at_original_size_and_at_a_long_edge() {
    let dir = tempdir().unwrap();
    let source = fixture(dir.path(), "rotated.jpg");
    let stored =
        image::load_from_memory_with_format(&fs::read(&source).unwrap(), ImageFormat::Jpeg)
            .unwrap()
            .into_rgb8();
    assert_eq!(stored.dimensions(), (1500, 3000));
    let web_ready = Selection::Id("web-ready");
    let before = Catalog::builtin().resolve(web_ready).unwrap();
    let convert = ImageExport {
        operation: ExportOperation::Convert,
        target: Some(Format::Webp),
        quality: Some(80),
        background: None,
        geometry: Geometry::Original,
        metadata: MetadataPolicy::StripExif,
        fit: None,
        adaptive: false,
    };
    let resize = ImageExport {
        operation: ExportOperation::Resize,
        geometry: Geometry::LongEdge { pixels: 1200 },
        ..convert
    };
    for (options, origin, suffix, size) in [
        (convert, Origin::Drop, "plims.webp", (3000, 1500)),
        (resize, Origin::Shortcut, "plims-1.webp", (1200, 600)),
    ] {
        let (info, bytes) = published(
            run(&source, origin, options),
            &source.with_extension(suffix),
        );
        assert_eq!(info.media_type, "image/webp");
        assert_eq!((info.width, info.height), size);
        assert!(!info.transparent);
        assert_eq!(&bytes[12..16], b"VP8 ");
        let mut decoder = WebPDecoder::new(Cursor::new(&bytes)).unwrap();
        assert_eq!(decoder.exif_metadata().unwrap(), None);
        let pixels = DynamicImage::from_decoder(decoder).unwrap().into_rgb8();
        assert_eq!(pixels.dimensions(), size);
        // EXIF 6 rotates the stored grid clockwise. Compare flat areas against
        // the decoded JPEG, away from subsampled color boundaries.
        for (x, y) in [(1, 1), (3, 1), (1, 3), (3, 3)] {
            let (u, v) = (x * size.0 / 4, y * size.1 / 4);
            let expected = stored
                .get_pixel(y * stored.width() / 4, (4 - x) * stored.height() / 4)
                .0;
            let actual = pixels.get_pixel(u, v).0;
            assert!(
                actual
                    .into_iter()
                    .zip(expected)
                    .all(|(a, b)| a.abs_diff(b) <= 24),
                "expected {expected:?}, got {actual:?} at ({u}, {v})"
            );
        }
    }
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 3);
    assert_eq!(Catalog::builtin().resolve(web_ready).unwrap(), before);
}

#[test]
fn transparent_to_jpeg_needs_an_explicit_matte_and_preserves_a_competing_file() {
    let dir = tempdir().unwrap();
    let source = fixture(dir.path(), "small.png");
    let competitor = source.with_extension("plims.jpg");
    fs::write(&competitor, b"existing").unwrap();
    let jpeg = ImageExport {
        operation: ExportOperation::Convert,
        target: Some(Format::Jpeg),
        quality: Some(85),
        background: None,
        geometry: Geometry::Original,
        metadata: MetadataPolicy::StripExif,
        fit: None,
        adaptive: false,
    };
    assert_eq!(
        run(&source, Origin::Drop, jpeg),
        Outcome::Failed(OutputError::Media(MediaError::BackgroundRequired))
    );
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 2);
    for (matte, suffix, expected) in [
        (Background::White, "plims-1.jpg", 255),
        (Background::Black, "plims-2.jpg", 0),
    ] {
        let options = ImageExport {
            background: Some(matte),
            ..jpeg
        };
        let (info, bytes) = published(
            run(&source, Origin::Shortcut, options),
            &source.with_extension(suffix),
        );
        assert_eq!(info.media_type, "image/jpeg");
        assert!(!info.transparent);
        let pixels = image::load_from_memory_with_format(&bytes, ImageFormat::Jpeg)
            .unwrap()
            .into_rgb8();
        assert_eq!(pixels.dimensions(), (640, 480));
        assert!(
            pixels
                .get_pixel(320, 240)
                .0
                .iter()
                .all(|c| c.abs_diff(expected) <= 3)
        );
    }
    assert_eq!(fs::read(competitor).unwrap(), b"existing");
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 4);
}

#[test]
fn oversized_resize_bounds_leave_the_small_lossless_samples_intact() {
    let dir = tempdir().unwrap();
    let source = fixture(dir.path(), "corners.png");
    let options = ImageExport {
        operation: ExportOperation::Resize,
        target: Some(Format::Webp),
        quality: None,
        background: None,
        geometry: Geometry::LongEdge { pixels: 1200 },
        metadata: MetadataPolicy::StripExif,
        fit: None,
        adaptive: false,
    };
    let expected = include_bytes!("../../../specs/fixtures/corners.rgba");
    for (origin, suffix) in [
        (Origin::Shortcut, "plims.webp"),
        (Origin::Drop, "plims-1.webp"),
    ] {
        let (info, bytes) = published(
            run(&source, origin, options),
            &source.with_extension(suffix),
        );
        assert!(info.transparent);
        let pixels = image::load_from_memory_with_format(&bytes, ImageFormat::WebP)
            .unwrap()
            .into_rgba8();
        assert_eq!(pixels.dimensions(), (3, 2));
        assert_eq!(pixels.as_raw(), expected);
    }
}

#[test]
fn quality_is_frozen_per_submission_to_a_shared_output_directory() {
    let input = tempdir().unwrap();
    let output = tempdir().unwrap();
    let state = tempdir().unwrap();
    let source = fixture(input.path(), "small.png");
    let original = fs::read(&source).unwrap();
    let directory = output.path();
    let engine = Engine::new(
        Limits {
            workers: 1,
            ..Limits::default()
        },
        state.path().into(),
    )
    .unwrap();
    let submit = |origin, catalog: &Catalog| {
        engine
            .submit(
                origin,
                vec![source.clone()],
                catalog,
                EXPORT,
                Destination::Directory(directory.into()),
            )
            .unwrap()
    };
    let mut options = ImageExport {
        operation: ExportOperation::Resize,
        target: Some(Format::Webp),
        quality: Some(35),
        background: None,
        geometry: Geometry::Percent { percent: 25 },
        metadata: MetadataPolicy::StripExif,
        fit: None,
        adaptive: false,
    };
    let first_catalog = Catalog::image_export(options);
    let first = submit(Origin::Drop, &first_catalog);
    options.quality = Some(95);
    let next_catalog = Catalog::image_export(options);
    let next = submit(Origin::Shortcut, &next_catalog);
    let read = |mut report: Report, catalog: Catalog, filename: &str| {
        assert_eq!(report.plan, catalog.resolve(EXPORT).unwrap());
        let outcome = report.items.pop().unwrap().outcome.unwrap();
        let (_, bytes) = published(outcome, &directory.join(filename));
        let pixels = image::load_from_memory_with_format(&bytes, ImageFormat::WebP)
            .unwrap()
            .into_rgba8();
        assert_eq!(pixels.dimensions(), (160, 120));
        assert_eq!(pixels.get_pixel(80, 60)[3], 0);
        assert_eq!(pixels.get_pixel(140, 20)[3], 128);
        bytes
    };
    let low = read(first.wait(), first_catalog, "small.plims.webp");
    let high = read(next.wait(), next_catalog, "small.plims-1.webp");
    assert_ne!(low, high);
    assert_eq!(fs::read(source).unwrap(), original);
    assert_eq!(fs::read_dir(input.path()).unwrap().count(), 1);
    assert_eq!(fs::read_dir(directory).unwrap().count(), 2);
    assert_eq!(fs::read_dir(state.path()).unwrap().count(), 0);
}

#[test]
fn png_optimization_skips_growth_but_an_explicit_conversion_keeps_it() {
    let dir = tempdir().unwrap();
    let source = fixture(dir.path(), "tiny.png");
    let optimize = ImageExport {
        operation: ExportOperation::Optimize,
        target: None,
        quality: None,
        background: None,
        geometry: Geometry::Original,
        metadata: MetadataPolicy::StripExif,
        fit: None,
        adaptive: false,
    };
    let Outcome::SkippedLarger { increase } = run(&source, Origin::Drop, optimize) else {
        panic!("the tiny fixture should not benefit from lossless re-encoding");
    };
    assert!(increase > 0);
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 1);
    let convert = ImageExport {
        operation: ExportOperation::Convert,
        target: Some(Format::Png),
        ..optimize
    };
    let path = source.with_extension("plims.png");
    let (info, _) = published(run(&source, Origin::Shortcut, convert), &path);
    assert_eq!(info.media_type, "image/png");
    assert_eq!(info.bytes, fs::metadata(&source).unwrap().len() + increase);
    let decode = |p: &Path| plims_media::decode(p, Default::default(), || Ok(())).unwrap();
    assert!(decode(&source).same_pixels(&decode(&path)));
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 2);
}

#[test]
fn exact_center_crop_keeps_native_samples_and_rejects_out_of_bounds_dimensions() {
    let dir = tempdir().unwrap();
    let source = fixture(dir.path(), "corners.png");
    let crop = ImageExport {
        operation: ExportOperation::Resize,
        target: Some(Format::Webp),
        quality: None,
        background: None,
        geometry: Geometry::Crop {
            width: 1,
            height: 2,
        },
        metadata: MetadataPolicy::StripExif,
        fit: None,
        adaptive: false,
    };
    let (info, bytes) = published(
        run(&source, Origin::Drop, crop),
        &source.with_extension("plims.webp"),
    );
    assert_eq!((info.width, info.height, info.transparent), (1, 2, true));
    let image = image::load_from_memory_with_format(&bytes, ImageFormat::WebP).unwrap();
    assert_eq!(
        &image.to_rgba8().into_raw(),
        &[0, 0, 0, 0, 255, 255, 255, 64]
    );
    let invalid = ImageExport {
        geometry: Geometry::Crop {
            width: 4,
            height: 2,
        },
        ..crop
    };
    assert_eq!(
        run(&source, Origin::Shortcut, invalid),
        Outcome::Failed(OutputError::Media(MediaError::InvalidCrop))
    );
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 2);
}

fn limited(bytes: u64, allow_resize: bool) -> ImageExport {
    ImageExport {
        operation: ExportOperation::Convert,
        target: Some(Format::Webp),
        geometry: Geometry::Original,
        quality: Some(92),
        background: None,
        metadata: MetadataPolicy::StripExif,
        fit: Some(plims_core::fit::SizeLimit {
            bytes,
            allow_resize,
        }),
        adaptive: false,
    }
}

#[test]
fn fit_checks_final_bytes_and_never_implicitly_reduces_resolution() {
    let dir = tempdir().unwrap();
    let source = fixture(dir.path(), "small.png");
    let impossible = Outcome::Failed(OutputError::TargetUnreachable);
    assert_eq!(run(&source, Origin::Drop, limited(1, false)), impossible);
    let lossless = ImageExport {
        quality: None,
        adaptive: true,
        ..limited(200_000, false)
    };
    let (info, bytes) = published(
        run(&source, Origin::Drop, lossless),
        &source.with_extension("plims.webp"),
    );
    assert!(info.bytes <= 200_000 && info.transparent);
    let original = plims_media::decode(&source, Default::default(), || Ok(())).unwrap();
    let result = plims_media::decode(
        &source.with_extension("plims.webp"),
        Default::default(),
        || Ok(()),
    )
    .unwrap();
    assert!(original.same_pixels(&result));
    for (delta, succeeds) in [(0, true), (1, false)] {
        let options = ImageExport {
            quality: None,
            adaptive: true,
            ..limited(info.bytes - delta, false)
        };
        let outcome = run(&source, Origin::Drop, options);
        if succeeds {
            assert_eq!(
                published(outcome, &source.with_extension("plims-1.webp")).1,
                bytes
            );
        } else {
            assert_eq!(outcome, impossible);
        }
    }
    let options = ImageExport {
        quality: None,
        ..limited(info.bytes / 2, true)
    };
    let (smaller, _) = published(
        run(&source, Origin::Drop, options),
        &source.with_extension("plims-2.webp"),
    );
    assert!(smaller.bytes <= info.bytes / 2 && smaller.width < info.width && smaller.transparent);
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 4);
    let invalid = Catalog::image_export(limited(0, true));
    assert!(invalid.resolve(EXPORT).is_err());
    assert_eq!(OutputError::TargetUnreachable.code(), "target_unreachable");
}

#[test]
fn bounded_search_fits_a_detailed_image_at_the_original_resolution() {
    let dir = tempdir().unwrap();
    let source = dir.path().join("detail.webp");
    // Deterministic noise avoids repeating scanlines that lossless WebP
    // could compress below the limit before the quality search starts.
    let mut seed = 43_u32;
    let pixels = image::RgbaImage::from_fn(512, 512, |x, _| {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        image::Rgba([
            seed as u8,
            (seed >> 14) as u8,
            (seed >> 24) as u8,
            if x < 30 { 100 } else { 255 },
        ])
    });
    pixels.save(&source).unwrap();
    let mut options = limited(200_000, false);
    options.quality = Some(100);
    let full = ImageExport {
        fit: None,
        ..options
    };
    let (before, _) = published(
        run(&source, Origin::Shortcut, full),
        &source.with_extension("plims.webp"),
    );
    assert!(
        before.bytes > 200_000,
        "unconstrained size was {}",
        before.bytes
    );
    // The lossless candidate cannot fit. Only Adaptive and manual lossy
    // requests may continue to quality search at the same dimensions.
    let lossless = ImageExport {
        quality: None,
        adaptive: true,
        ..options
    };
    assert_eq!(
        run(&source, Origin::Shortcut, lossless),
        Outcome::Failed(OutputError::TargetUnreachable)
    );
    for (index, adaptive) in [(1, false), (2, true)] {
        let (info, data) = published(
            run(
                &source,
                Origin::Shortcut,
                ImageExport {
                    adaptive,
                    ..options
                },
            ),
            &source.with_extension(format!("plims-{index}.webp")),
        );
        assert!(info.bytes <= 200_000 && info.transparent);
        assert_eq!((info.width, info.height), (512, 512));
        let decoded = image::load_from_memory(&data).unwrap().to_rgba8();
        assert!(
            decoded
                .pixels()
                .zip(pixels.pixels())
                .all(|(a, b)| a[3] == b[3])
        );
    }
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 4);
}

#[test]
fn comparison_preview_is_bounded_cancellable_and_has_no_publication_path() {
    let dir = tempdir().unwrap();
    let source = fixture(dir.path(), "rotated.jpg");
    let original = fs::read(&source).unwrap();
    let options = ImageExport {
        target: Some(Format::Jpeg),
        ..limited(1, false)
    };
    assert_eq!(
        plims_core::fit::preview(&source, options, || true),
        Err(MediaError::Cancelled)
    );
    let (sample, estimate) = plims_core::fit::preview(&source, options, || false).unwrap();
    let image = image::load_from_memory(&sample).unwrap();
    assert_eq!((image.width(), image.height()), (1280, 640));
    assert!(estimate > sample.len() as u64);
    assert_eq!(fs::read(&source).unwrap(), original);
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 1);
}
