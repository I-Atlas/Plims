//! One headless implementation for the CLI and native hosts.

#[cfg(all(target_os = "macos", not(target_arch = "aarch64")))]
compile_error!("Plims requires Apple Silicon (aarch64-apple-darwin).");

pub mod catalog;
#[cfg(unix)]
pub mod discovery;
pub mod fit;
pub mod images;
pub mod jobs;
pub mod output;
pub mod video;

use std::path::Path;

pub use plims_media::{DecodeLimits, ImageInfo, MediaError};

pub fn inspect(path: &Path) -> Result<ImageInfo, MediaError> {
    inspect_with_limits(path, DecodeLimits::default())
}

pub fn inspect_with_limits(path: &Path, limits: DecodeLimits) -> Result<ImageInfo, MediaError> {
    let deadline = std::time::Instant::now() + limits.timeout;
    let image = plims_media::decode(path, limits, || {
        if std::time::Instant::now() >= deadline {
            Err(MediaError::Timeout)
        } else {
            Ok(())
        }
    })?;
    Ok(image.info)
}
