//! Windows M0 console host. The tray and drop surface arrive in M1.
use std::path::Path;
use std::process::ExitCode;

use plims_core::{MediaError, inspect};

fn probe(path: &Path) -> Result<String, MediaError> {
    let image = inspect(path)?;
    Ok(format!(
        "{} {}x{} ({} bytes, transparency: {})",
        image.media_type, image.width, image.height, image.bytes, image.transparent,
    ))
}

fn main() -> ExitCode {
    if !cfg!(all(target_os = "windows", target_arch = "x86_64")) {
        eprintln!("This host requires Windows 11 x64");
        return ExitCode::FAILURE;
    }
    let mut args = std::env::args_os().skip(1);
    let (Some(path), None) = (args.next(), args.next()) else {
        eprintln!("Usage: plims-windows <local PNG or JPEG>");
        return ExitCode::from(2);
    };
    match probe(Path::new(&path)) {
        Ok(description) => {
            println!("{description}");
            ExitCode::SUCCESS
        }
        Err(error) => {
            eprintln!("{}", error.code());
            ExitCode::from(3)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn host_reports_dimensions_and_closes_inputs_on_both_paths() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("写真 (1).png");
        for (contents, expected) in [
            (
                include_bytes!("../../../specs/fixtures/corners.png").as_slice(),
                Ok("image/png 3x2 (94 bytes, transparency: true)".into()),
            ),
            (
                include_bytes!("../../../specs/fixtures/corrupt.png").as_slice(),
                Err(MediaError::Corrupt),
            ),
        ] {
            fs::write(&path, contents).unwrap();
            assert_eq!(probe(&path), expected);
            #[cfg(windows)]
            {
                use std::os::windows::fs::OpenOptionsExt;
                let exclusive = fs::OpenOptions::new()
                    .read(true)
                    .share_mode(0)
                    .open(&path)
                    .unwrap();
                drop(exclusive);
            }
            assert_eq!(fs::read(&path).unwrap(), contents);
            fs::remove_file(&path).unwrap();
        }
    }
}
