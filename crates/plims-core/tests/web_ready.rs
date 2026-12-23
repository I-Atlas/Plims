use std::fs;
use std::path::Path;

use image::{ImageFormat, RgbaImage};
use plims_core::ImageInfo;
use plims_core::catalog::{Catalog, Selection};
use plims_core::jobs::{Engine, Item, Limits, Origin, Outcome};
use plims_core::output::Destination;
use tempfile::tempdir;

fn export(names: &[&str], sibling: bool) -> Vec<(ImageInfo, RgbaImage)> {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../specs/fixtures");
    let inputs = tempdir().unwrap();
    let outputs = tempdir().unwrap();
    let state = tempdir().unwrap();
    let paths = names
        .iter()
        .map(|name| {
            let path = inputs.path().join(name);
            fs::copy(fixtures.join(name), &path).unwrap();
            path
        })
        .collect();
    let (destination, directory) = if sibling {
        (Destination::Sibling, inputs.path())
    } else {
        (
            Destination::Directory(outputs.path().into()),
            outputs.path(),
        )
    };
    let directory = directory.canonicalize().unwrap();
    let engine = Engine::new(Limits::default(), state.path().into()).unwrap();
    let report = engine
        .submit(
            Origin::Cli,
            paths,
            &Catalog::builtin(),
            Selection::Id("web-ready"),
            destination,
        )
        .unwrap()
        .wait();
    assert_eq!(report.progress(), (names.len(), names.len()));
    assert_eq!(fs::read_dir(state.path()).unwrap().count(), 0);
    let sibling_count = if sibling { names.len() } else { 0 };
    assert_eq!(
        fs::read_dir(inputs.path()).unwrap().count(),
        names.len() + sibling_count
    );
    assert_eq!(
        fs::read_dir(outputs.path()).unwrap().count(),
        names.len() - sibling_count
    );

    report
        .items
        .iter()
        .zip(names)
        .map(|(item, name)| {
            let original = fs::read(fixtures.join(name)).unwrap();
            assert_eq!(item.source, inputs.path().join(name));
            assert_eq!(fs::read(&item.source).unwrap(), original);
            let info = item.info.unwrap();
            assert_eq!(info.bytes, original.len() as u64);

            let expected = directory.join(name).with_extension("plims.webp");
            let image = read_webp(item, &expected, info.transparent);
            (info, image)
        })
        .collect()
}

// Inspect the published bytes independently of the engine's verification step.
fn read_webp(item: &Item, expected: &Path, transparent: bool) -> RgbaImage {
    let Some(Outcome::Published { path, info, .. }) = &item.outcome else {
        panic!(
            "expected a published WebP for {expected:?}, got {:?}",
            item.outcome
        );
    };
    assert_eq!(path, expected);
    let bytes = fs::read(path).unwrap();
    assert_eq!(image::guess_format(&bytes).unwrap(), ImageFormat::WebP);
    let image = image::load_from_memory_with_format(&bytes, ImageFormat::WebP).unwrap();
    assert_eq!(info.media_type, "image/webp");
    assert_eq!(info.bytes, bytes.len() as u64);
    assert_eq!((info.width, info.height), (image.width(), image.height()));
    assert_eq!(info.transparent, transparent);
    image.into_rgba8()
}

fn corners(image: &RgbaImage) -> [[u8; 4]; 4] {
    let right = image.width() - 1;
    let bottom = image.height() - 1;
    [(0, 0), (right, 0), (0, bottom), (right, bottom)].map(|(x, y)| image.get_pixel(x, y).0)
}

fn check_pattern(image: &RgbaImage) {
    assert_eq!(
        corners(image),
        [
            [255, 0, 0, 255],
            [0, 255, 0, 128],
            [0, 0, 255, 64],
            [255, 255, 0, 255],
        ]
    );
    // Sample both sides of each clear boundary away from resampling edges.
    for (x, y, alpha) in [
        (45, 35, 255),
        (55, 35, 128),
        (35, 45, 255),
        (45, 45, 0),
        (55, 45, 0),
        (65, 45, 128),
        (35, 55, 64),
        (45, 55, 0),
        (55, 55, 0),
        (65, 55, 255),
        (45, 65, 64),
        (55, 65, 255),
    ] {
        assert_eq!(
            image.get_pixel(image.width() * x / 100, image.height() * y / 100)[3],
            alpha
        );
    }
}

#[test]
fn transparent_landscape_becomes_a_separate_webp() {
    let results = export(&["landscape.png"], true);
    let (info, image) = &results[0];
    assert_eq!(info.media_type, "image/png");
    assert!(info.transparent);
    assert_eq!((info.width, info.height), (3000, 1500));
    assert_eq!(image.dimensions(), (1920, 960));
    check_pattern(image);
}

#[test]
fn portrait_and_small_image_fit_independently_in_one_batch() {
    let results = export(&["upright.png", "small.png"], false);
    let (portrait, fitted) = &results[0];
    let (small, unscaled) = &results[1];
    assert_eq!((portrait.width, portrait.height), (1500, 3000));
    assert_eq!(fitted.dimensions(), (960, 1920));
    assert_eq!((small.width, small.height), (640, 480));
    assert_eq!(unscaled.dimensions(), (640, 480));
    check_pattern(fitted);
    check_pattern(unscaled);
}

#[test]
fn jpeg_rotation_is_applied_once_before_fitting() {
    let results = export(&["rotated.jpg"], false);
    let (info, image) = &results[0];
    assert_eq!(info.media_type, "image/jpeg");
    assert!(!info.transparent);
    assert_eq!((info.width, info.height), (3000, 1500));
    assert_eq!(image.dimensions(), (1920, 960));
    // Compare with the decoded JPEG, since compression changes the RGB samples.
    let original = image::load_from_memory_with_format(
        include_bytes!("../../../specs/fixtures/rotated.jpg"),
        ImageFormat::Jpeg,
    )
    .unwrap()
    .into_rgba8();
    assert_eq!(original.dimensions(), (1500, 3000));
    let [red, green, blue, yellow] = corners(&original);
    assert_eq!(corners(image), [blue, red, yellow, green]);
}
