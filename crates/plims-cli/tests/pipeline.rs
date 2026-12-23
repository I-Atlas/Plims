use std::fs;
use std::path::Path;
use std::process::{Command, Output, Stdio};

use serde_json::Value;

const PNG: &[u8] = include_bytes!("../../../specs/fixtures/corners.png");
const CORRUPT: &[u8] = include_bytes!("../../../specs/fixtures/corrupt.png");

fn pipeline(id: &str) -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_plims"));
    command.args(["pipeline", "run", id, "--json"]);
    command
}

fn result(output: Output, expected: i32) -> Value {
    let diagnostics = String::from_utf8_lossy(&output.stderr);
    assert_eq!(output.status.code(), Some(expected), "{diagnostics}");
    assert_eq!(diagnostics.is_empty(), expected == 0);
    assert!(!diagnostics.contains("private"));
    serde_json::from_slice(&output.stdout).unwrap()
}

#[test]
fn waits_for_a_verified_export_and_keeps_larger_explicit_conversions() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("photo.png");
    fs::write(&input, PNG).unwrap();
    let out = dir.path().join("out");
    fs::create_dir(&out).unwrap();
    let report = result(
        pipeline("web-ready")
            .arg(&input)
            .arg("--output-dir")
            .arg(&out)
            .output()
            .unwrap(),
        0,
    );
    assert_eq!(report["preset"], "web-ready");
    assert_eq!(report["revision"], 1);
    assert_eq!(report["steps"][1]["max_width"], 1920);
    assert_eq!(report["steps"][2]["format"], "webp");
    let item = &report["items"][0];
    assert_eq!(item["status"], "published");
    assert_eq!(item["input"]["bytes"], PNG.len() as u64);
    assert_eq!(item["output"]["media_type"], "image/webp");
    assert_eq!(item["output"]["transparent"], true);
    let path = Path::new(item["destination"].as_str().unwrap());
    assert_eq!(path, out.canonicalize().unwrap().join("photo.plims.webp"));
    let bytes = fs::read(path).unwrap();
    assert_eq!(&bytes[8..12], b"WEBP");
    assert_eq!(item["output"]["bytes"], bytes.len() as u64);
    assert_eq!(item["size_change"]["kind"], "increased");
    assert_eq!(
        item["size_change"]["bytes"],
        (bytes.len() - PNG.len()) as u64
    );
    assert_eq!(item["warning"], "size_increased");
    assert_eq!(fs::read(input).unwrap(), PNG);
}

#[test]
fn concurrent_cli_processes_report_their_own_colliding_exports() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("out");
    fs::create_dir(&out).unwrap();
    let out = out.canonicalize().unwrap();
    let existing = out.join("фото.plims.webp");
    fs::write(&existing, b"keep").unwrap();

    let portrait = include_bytes!("../../../specs/fixtures/portrait.png");
    let inputs = [("north", PNG, 3, 2), ("south", portrait.as_slice(), 2, 3)].map(
        |(folder, bytes, width, height)| {
            let folder = dir.path().join(folder);
            fs::create_dir(&folder).unwrap();
            let source = folder.join("фото.png");
            fs::write(&source, bytes).unwrap();
            (source, bytes, width, height)
        },
    );
    let writers = inputs.each_ref().map(|(source, ..)| {
        pipeline("web-ready")
            .arg(source)
            .arg("--output-dir")
            .arg(&out)
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap()
    });
    let mut destinations = Vec::new();
    for (writer, (source, bytes, width, height)) in writers.into_iter().zip(inputs) {
        let report = result(writer.wait_with_output().unwrap(), 0);
        let item = &report["items"][0];
        assert_eq!(item["status"], "published");
        assert_eq!(item["output"]["width"], width);
        assert_eq!(item["output"]["height"], height);
        let path = Path::new(item["destination"].as_str().unwrap());
        let output = fs::read(path).unwrap();
        assert_eq!(&output[8..12], b"WEBP");
        assert_eq!(item["output"]["bytes"], output.len() as u64);
        destinations.push(path.to_owned());
        assert_eq!(fs::read(source).unwrap(), bytes);
    }
    destinations.sort();
    assert_eq!(
        destinations,
        [out.join("фото.plims-1.webp"), out.join("фото.plims-2.webp")]
    );
    assert_eq!(fs::read(existing).unwrap(), b"keep");
    assert_eq!(fs::read_dir(out).unwrap().count(), 3);
}

#[test]
fn invalid_requests_processing_failures_and_partial_batches_are_distinct() {
    let dir = tempfile::tempdir().unwrap();
    let bad = dir.path().join("private.jpg");
    let good = dir.path().join("small.png");
    fs::write(&bad, CORRUPT).unwrap();
    fs::write(&good, PNG).unwrap();
    let unknown = result(pipeline("private").arg(&good).output().unwrap(), 2);
    assert_eq!(unknown["error"], "unknown_preset");
    let invalid = result(pipeline("web-ready").output().unwrap(), 2);
    assert_eq!(invalid["error"], "invalid_request");
    let failure = result(pipeline("web-ready").arg(&bad).output().unwrap(), 3);
    assert_eq!(failure["items"][0]["error"], "corrupt_media");
    assert!(!failure.to_string().contains("private"));
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 2);
    let mixed = result(
        pipeline("web-ready").arg(&bad).arg(&good).output().unwrap(),
        4,
    );
    let items = mixed["items"].as_array().unwrap();
    assert_eq!(items.len(), 2);
    assert_eq!(items[0]["status"], "failed");
    assert_eq!(items[0]["error"], "corrupt_media");
    assert!(items[0].get("destination").is_none());
    assert_eq!(items[1]["status"], "published");
    assert!(dir.path().join("small.plims.webp").is_file());
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 3);
    assert_eq!(fs::read(bad).unwrap(), CORRUPT);
    assert_eq!(fs::read(good).unwrap(), PNG);
}

#[cfg(unix)]
#[test]
fn interrupt_keeps_committed_results_and_drains_queued_work() {
    use std::time::{Duration, Instant};

    let dir = tempfile::tempdir().unwrap();
    let first = dir.path().join("first.png");
    let large = dir.path().join("large.png");
    let landscape = include_bytes!("../../../specs/fixtures/landscape.png");
    fs::write(&first, PNG).unwrap();
    fs::write(&large, landscape).unwrap();
    let mut child = pipeline("web-ready")
        .arg(&first)
        .args([&large; 8])
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    // A real committed file establishes that submission and signal handling
    // are live. No fixed delay or special test-only option in the CLI.
    let deadline = Instant::now() + Duration::from_secs(30);
    while !dir.path().join("first.plims.webp").exists() {
        if child.try_wait().unwrap().is_some() || Instant::now() >= deadline {
            let _ = child.kill();
            let _ = child.wait();
            panic!("first export never appeared");
        }
        std::thread::sleep(Duration::from_millis(5));
    }
    assert!(
        Command::new("/bin/kill")
            .arg("-INT")
            .arg(child.id().to_string())
            .status()
            .unwrap()
            .success()
    );
    let report = result(child.wait_with_output().unwrap(), 130);
    let items = report["items"].as_array().unwrap();
    assert_eq!(items.len(), 9);
    assert_eq!(items[0]["status"], "published");
    assert!(items.iter().any(|i| i["status"] == "cancelled"));
    let mut published = 0;
    for item in items {
        if item["status"] == "published" {
            assert!(Path::new(item["destination"].as_str().unwrap()).is_file());
            published += 1;
        } else {
            assert_eq!(item["status"], "cancelled");
            assert!(item.get("destination").is_none());
        }
    }
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 2 + published);
    assert_eq!(fs::read(first).unwrap(), PNG);
    assert_eq!(fs::read(large).unwrap(), landscape);
}
