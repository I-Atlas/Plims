#![cfg(all(target_os = "macos", target_arch = "aarch64"))]

uniffi::setup_scaffolding!();

mod desktop;
mod discovery;
mod images;
mod video;
pub use desktop::{
    BatchExport, BatchPlanner, BatchPreview, DesktopEngine, DesktopItem, DesktopSubmission,
    desktop_output_preview, output_name_preview,
};
pub use discovery::{BatchDiscovery, DiscoveredInput};
pub use images::{DesktopCodec, DesktopExport, image_capabilities};
pub use video::DesktopVideoResult;

#[derive(uniffi::Record)]
pub struct ProbeInfo {
    pub media_type: String,
    pub width: u32,
    pub height: u32,
    pub bytes: u64,
    pub transparent: bool,
}

#[derive(uniffi::Enum)]
pub enum ProbeResult {
    Success { info: ProbeInfo },
    Failure { code: String },
}

#[uniffi::export]
pub fn probe_image(path: String) -> ProbeResult {
    match plims_core::inspect(path.as_ref()) {
        Ok(info) => ProbeResult::Success {
            info: ProbeInfo {
                media_type: info.media_type.to_owned(),
                width: info.width,
                height: info.height,
                bytes: info.bytes,
                transparent: info.transparent,
            },
        },
        Err(error) => ProbeResult::Failure {
            code: error.code().to_owned(),
        },
    }
}
