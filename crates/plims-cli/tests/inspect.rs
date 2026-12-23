use std::fs;
use std::process::Command;

use serde_json::Value;

#[test]
fn inspect_is_repeatable_and_keeps_paths_out_of_errors() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("private $ (Ω).jpg");
    let bytes = include_bytes!("../../../specs/fixtures/corners.png");
    fs::write(&input, bytes).unwrap();
    let inspect = || {
        Command::new(env!("CARGO_BIN_EXE_plims"))
            .arg("inspect")
            .arg(&input)
            .arg("--json")
            .output()
            .unwrap()
    };
    for _ in 0..2 {
        let run = inspect();
        assert!(run.status.success());
        assert!(run.stderr.is_empty());
        let info: Value = serde_json::from_slice(&run.stdout).unwrap();
        assert_eq!(info["width"], 3);
        assert_eq!(info["height"], 2);
        assert_eq!(info["media_type"], "image/png");
        assert_eq!(info["transparent"], true);
        assert_eq!(info["bytes"], 94);
        assert_eq!(fs::read(&input).unwrap(), bytes.as_slice());
    }
    fs::write(
        &input,
        include_bytes!("../../../specs/fixtures/corrupt.png"),
    )
    .unwrap();
    let failure = inspect();
    assert_eq!(failure.status.code(), Some(3));
    let err: Value = serde_json::from_slice(&failure.stdout).unwrap();
    assert_eq!(err, serde_json::json!({"error": "corrupt_media"}));
    assert!(!String::from_utf8_lossy(&failure.stderr).contains("private"));
    let invalid = Command::new(env!("CARGO_BIN_EXE_plims"))
        .args(["inspect", "--private-flag"])
        .output()
        .unwrap();
    assert_eq!(invalid.status.code(), Some(2));
    assert!(!String::from_utf8_lossy(&invalid.stderr).contains("private"));
}
