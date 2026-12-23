use std::fs;
use std::path::Path;

use plims_media::{DecodeLimits, MediaError, decode};

const PNG: &[u8] = include_bytes!("../../../specs/fixtures/corners.png");
const JPEG: &[u8] = include_bytes!("../../../specs/fixtures/rotated.jpg");

#[test]
fn inspect_tagged_jpeg_by_content_and_enforce_budgets() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("photo.png");
    fs::write(&path, JPEG).unwrap();
    let run = |limits| decode(&path, limits, || Ok(()));
    let limits = DecodeLimits::default();
    let image = run(limits).unwrap();
    assert_eq!(image.info.media_type, "image/jpeg");
    assert_eq!((image.info.width, image.info.height), (3000, 1500));
    assert_eq!(image.info.bytes, JPEG.len() as u64);
    assert!(!image.info.transparent);
    assert_eq!(
        run(DecodeLimits {
            pixels: 4_499_999,
            ..limits
        })
        .unwrap_err(),
        MediaError::PixelLimit
    );
    assert_eq!(
        run(DecodeLimits {
            memory: 20 * 1024 * 1024,
            ..limits
        })
        .unwrap_err(),
        MediaError::MemoryLimit
    );
    let checks = std::cell::Cell::new(0);
    let error = decode(&path, limits, || {
        checks.set(checks.get() + 1);
        if checks.get() == 100 {
            return Err(MediaError::Cancelled);
        }
        Ok(())
    })
    .unwrap_err();
    assert_eq!(error, MediaError::Cancelled);
    assert_eq!(fs::read(path).unwrap(), JPEG);
}

#[test]
fn reject_indirect_input_and_corruption_without_path_disclosure() {
    let dir = tempfile::tempdir().unwrap();
    let check = |path: &Path| decode(path, DecodeLimits::default(), || Ok(())).unwrap_err();
    for path in [
        "https://example.invalid/photo.png",
        "//host/share",
        "-i",
        "file:///test",
    ] {
        assert_eq!(check(Path::new(path)), MediaError::InvalidInput);
    }
    let path = dir.path().join("private.png");
    for cut in [2, 33, JPEG.len() / 2, JPEG.len() - 1] {
        fs::write(&path, &JPEG[..cut]).unwrap();
        assert_eq!(check(&path), MediaError::Corrupt, "cut at byte {cut}");
    }
    let playlist = b"#EXTM3U\nhttps://example.invalid/segment\n";
    fs::write(&path, playlist).unwrap();
    assert_eq!(check(&path), MediaError::Unsupported);
    fs::write(
        &path,
        include_bytes!("../../../specs/fixtures/oversize.png"),
    )
    .unwrap();
    assert_eq!(check(&path), MediaError::PixelLimit);
    for cut in [8, 33, 60, PNG.len() - 1] {
        fs::write(&path, &PNG[..cut]).unwrap();
        assert_eq!(check(&path), MediaError::Corrupt);
    }
    fs::remove_file(&path).unwrap();
    assert!(!check(&path).to_string().contains("private"));
}

#[test]
fn exact_decode_boundaries() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("tiny.png");
    fs::write(&path, PNG).unwrap();
    let exact = DecodeLimits {
        input_bytes: 94,
        pixels: 6,
        memory: 16 * 1024 * 1024 + 94 + 24,
        ..DecodeLimits::default()
    };
    let run = |limits| decode(&path, limits, || Ok(()));
    assert!(run(exact).is_ok());
    assert_eq!(
        run(DecodeLimits {
            input_bytes: 93,
            ..exact
        })
        .unwrap_err(),
        MediaError::InputLimit
    );
    assert_eq!(
        run(DecodeLimits { pixels: 5, ..exact }).unwrap_err(),
        MediaError::PixelLimit
    );
    assert_eq!(
        run(DecodeLimits {
            memory: exact.memory - 1,
            ..exact
        })
        .unwrap_err(),
        MediaError::MemoryLimit
    );
    assert_eq!(fs::read(path).unwrap(), PNG);
}

#[cfg(unix)]
#[test]
fn reject_directories_and_symlinks() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("file.png");
    fs::write(&path, PNG).unwrap();
    let link = dir.path().join("link.png");
    std::os::unix::fs::symlink(&path, &link).unwrap();
    for invalid in [dir.path(), &link] {
        assert_eq!(
            decode(invalid, DecodeLimits::default(), || Ok(())).unwrap_err(),
            MediaError::InvalidInput
        );
    }
    assert_eq!(fs::read(path).unwrap(), PNG);
}
