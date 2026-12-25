use super::*;
use std::fs;
use std::os::unix::fs::{DirBuilderExt, MetadataExt, symlink};
use std::sync::atomic::{AtomicU64, Ordering};

const PNG: &[u8] = include_bytes!("../../../../specs/fixtures/corners.png");
const LANDSCAPE: &[u8] = include_bytes!("../../../../specs/fixtures/landscape.png");

struct Workspace {
    directory: PathBuf,
    journal: PathBuf,
}

impl Workspace {
    fn new() -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let id = NEXT.fetch_add(1, Ordering::Relaxed);
        let directory = std::env::temp_dir().join(format!("plims-ffi-{}-{id}", std::process::id()));
        fs::DirBuilder::new()
            .mode(0o700)
            .create(&directory)
            .unwrap();
        let directory = directory.canonicalize().unwrap();
        let journal = directory.join("journal");
        fs::DirBuilder::new().mode(0o700).create(&journal).unwrap();
        Self { directory, journal }
    }

    fn engine(&self) -> Arc<DesktopEngine> {
        DesktopEngine::new(self.journal.to_str().unwrap().into())
    }

    fn input(&self, name: &str, data: &[u8]) -> String {
        let path = self.directory.join(name);
        fs::write(&path, data).unwrap();
        path.to_str().unwrap().into()
    }

    fn assert_clean(&self) {
        assert_eq!(fs::read_dir(&self.journal).unwrap().count(), 0);
        for entry in fs::read_dir(&self.directory).unwrap() {
            assert_ne!(entry.unwrap().path().extension(), Some("part".as_ref()));
        }
    }
}

impl Drop for Workspace {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.directory).unwrap();
    }
}

fn completed(engine: &DesktopEngine, id: u64) -> Vec<DesktopItem> {
    let job = engine.session.lock().unwrap().jobs[&id].clone();
    job.wait();
    let items = engine.snapshot(id);
    assert!(!items.is_empty());
    assert!(items.iter().all(|item| item.phase == "finished"));
    items
}

#[test]
fn mixed_drop_preserves_input_order_and_the_actual_colliding_output() {
    let workspace = Workspace::new();
    let source = workspace.input("写真.png", PNG);
    let competitor = workspace.input("写真.plims.webp", b"existing");
    let broken = workspace.input("private.png", &PNG[..8]);
    let engine = workspace.engine();
    let submission = engine.submit(vec![source.clone(), broken], true);
    assert!(submission.error.is_none());
    let id = submission.job_id.unwrap();
    let items = completed(&engine, id);
    assert_eq!(items.len(), 2);
    let result = &items[0];
    assert_eq!(result.index, 0);
    assert_eq!(result.source, source);
    assert_eq!(result.status, "published");
    assert_eq!(result.input_bytes, Some(PNG.len() as u64));
    let path = workspace.directory.join("写真.plims-1.webp");
    assert_eq!(result.destination.as_deref(), path.to_str());
    assert_eq!(
        result.output_bytes,
        Some(fs::metadata(&path).unwrap().len())
    );
    assert_eq!(result.error, None);
    assert_eq!(items[1].index, 1);
    assert_eq!(items[1].status, "failed");
    assert_eq!(items[1].error.as_deref(), Some("corrupt_media"));
    assert_eq!(items[1].output_bytes, None);
    assert_eq!(items[1].destination, None);
    engine.cancel(id);
    assert_eq!(engine.snapshot(id)[0].status, "published");
    engine.forget(id);
    engine.forget(id);
    assert!(engine.snapshot(id).is_empty());
    assert_eq!(fs::read(source).unwrap(), PNG);
    assert_eq!(fs::read(competitor).unwrap(), b"existing");
    assert_eq!(&fs::read(path).unwrap()[8..12], b"WEBP");
    workspace.assert_clean();
}

#[test]
fn cancelling_a_pending_drop_leaves_the_chooser_job_alone() {
    let workspace = Workspace::new();
    let engine = workspace.engine();
    let large = workspace.input("large.png", LANDSCAPE);
    let small = workspace.input("small.png", PNG);
    let pending = engine.submit(vec![large.clone(); 8], true).job_id.unwrap();
    let independent = engine.submit(vec![small], false).job_id.unwrap();
    engine.forget(pending);
    assert_eq!(engine.snapshot(pending).len(), 8);
    engine.cancel(pending);
    engine.cancel(pending);
    let cancelled = completed(&engine, pending);
    assert!(cancelled.iter().any(|item| item.status == "cancelled"));
    for item in &cancelled {
        if item.status == "cancelled" {
            assert_eq!(item.destination, None);
            assert_eq!(item.output_bytes, None);
        } else {
            assert_eq!(item.status, "published");
        }
    }
    assert_eq!(completed(&engine, independent)[0].status, "published");
    assert_eq!(fs::read(large).unwrap(), LANDSCAPE);
    workspace.assert_clean();
}

#[test]
fn shutdown_drains_the_queue_and_refuses_new_work() {
    let workspace = Workspace::new();
    let engine = workspace.engine();
    let large = workspace.input("large.png", LANDSCAPE);
    let id = engine.submit(vec![large.clone(); 8], false).job_id.unwrap();
    engine.shutdown();
    engine.shutdown();
    let items = engine.snapshot(id);
    assert_eq!(items.len(), 8);
    assert!(items.iter().all(|item| item.phase == "finished"));
    assert!(items.iter().any(|item| item.status == "cancelled"));
    let refused = engine.submit(vec![large], true);
    assert_eq!(refused.job_id, None);
    assert_eq!(refused.error.as_deref(), Some("shutdown"));
    workspace.assert_clean();
}

#[test]
fn startup_recovers_owned_partials_and_rejects_bad_journals() {
    let workspace = Workspace::new();
    let path = workspace.directory.join(".plims-abandoned.part");
    fs::write(&path, b"incomplete").unwrap();
    let metadata = path.metadata().unwrap();
    let mut record = b"PLIMS1\0".to_vec();
    record.extend(metadata.dev().to_le_bytes());
    record.extend(metadata.ino().to_le_bytes());
    record.extend(path.as_os_str().as_encoded_bytes());
    fs::write(workspace.journal.join("stage-abandoned.owner"), record).unwrap();

    let link = workspace.directory.join("symlink");
    symlink(&workspace.journal, &link).unwrap();
    for invalid in [link, workspace.directory.join("missing")] {
        let engine = DesktopEngine::new(invalid.to_str().unwrap().into());
        let response = engine.submit(vec!["private".into()], false);
        assert!(response.job_id.is_none());
        assert_eq!(response.error.as_deref(), Some("storage_failed"));
        assert!(path.exists());
    }
    let engine = workspace.engine();
    assert_eq!(
        engine.submit(vec![], true).error.as_deref(),
        Some("invalid_input")
    );
    workspace.assert_clean();
}

#[test]
fn retention_capacity_is_released_only_after_dismissal() {
    let workspace = Workspace::new();
    let engine = workspace.engine();
    let bad = workspace.input("corrupt.png", &PNG[..8]);
    let submit = || engine.submit(vec![bad.clone()], false);
    let mut ids = Vec::new();
    for _ in 0..MAX_RETAINED_JOBS {
        let id = submit().job_id.unwrap();
        completed(&engine, id);
        ids.push(id);
    }
    assert_eq!(submit().error.as_deref(), Some("capacity"));
    assert_eq!(engine.snapshot(ids[0]).len(), 1);
    engine.forget(ids[0]);
    let replacement = submit().job_id.unwrap();
    assert_ne!(replacement, ids[0]);
    assert!(engine.snapshot(ids[0]).is_empty());
    completed(&engine, replacement);
    workspace.assert_clean();
}

#[test]
fn configured_web_ready_previews_dates_and_claims_a_unique_destination_per_input() {
    let workspace = Workspace::new();
    let engine = workspace.engine();
    let source = workspace.input("雪.jpg", PNG);
    let output = workspace.directory.join("out");
    fs::create_dir(&output).unwrap();
    let directory = output.to_str().map(String::from);
    let template = Some("{year}/{month}/{name}-{width}x{height}.{ext}".to_owned());
    let preview = || {
        desktop_output_preview(source.clone(), None, directory.clone(), template.clone())
            .map(PathBuf::from)
            .unwrap()
    };
    let first = preview();
    assert_eq!(first.strip_prefix(&output).unwrap().components().count(), 3);
    assert!(first.ends_with("雪-3x2.webp"));
    assert_eq!(fs::read_dir(&output).unwrap().count(), 0);

    let id = engine
        .submit_configured(
            vec![source.clone(), source.clone()],
            true,
            None,
            directory.clone(),
            template.clone(),
            false,
        )
        .job_id
        .unwrap();
    let items = completed(&engine, id);
    let mut paths = Vec::new();
    for item in items {
        assert_eq!(item.status, "published");
        assert_eq!(
            (item.input_format, item.input_width, item.input_height),
            (Some(Format::Png), Some(3), Some(2))
        );
        assert_eq!(item.input_transparent, Some(true));
        assert_eq!(
            (item.output_format, item.output_width, item.output_height),
            (Some(Format::Webp), Some(3), Some(2))
        );
        let path = PathBuf::from(item.destination.unwrap());
        assert_eq!(&fs::read(&path).unwrap()[8..12], b"WEBP");
        paths.push(path);
    }
    assert!(paths.contains(&first));
    assert!(paths.contains(&first.with_file_name("雪-3x2-1.webp")));
    assert_eq!(preview(), first.with_file_name("雪-3x2-2.webp"));
    assert_eq!(fs::read(source).unwrap(), PNG);
    workspace.assert_clean();
}

#[test]
fn previews_and_publication_agree_about_geometry_metadata_and_occupied_names() {
    use plims_core::images::{Geometry, ImageExport, MetadataPolicy};
    let workspace = Workspace::new();
    let source = workspace.input("sample.png", PNG);
    let engine = workspace.engine();
    let template = Some("{name}-{width}x{height}.{ext}".to_owned());
    assert_eq!(
        output_name_preview(
            "sample.png".into(),
            None,
            template.clone(),
            Format::Webp,
            1,
            2
        )
        .as_deref(),
        Some("sample-1x2.webp")
    );
    for (geometry, suffix, size) in [
        (
            Geometry::Crop {
                width: 1,
                height: 2,
            },
            "1x2",
            (1, 2),
        ),
        (Geometry::Percent { percent: 50 }, "2x1", (2, 1)),
    ] {
        let request = || DesktopExport {
            options: ImageExport {
                operation: ExportOperation::Resize,
                target: Some(Format::Webp),
                geometry,
                quality: None,
                background: None,
                metadata: MetadataPolicy::StripExif,
                fit: None,
                adaptive: false,
            },
            output_directory: None,
        };
        let competitor = workspace.input(&format!("sample-{suffix}.webp"), b"keep");
        let preview =
            desktop_output_preview(source.clone(), Some(request()), None, template.clone())
                .unwrap();
        assert!(preview.ends_with(&format!("sample-{suffix}-1.webp")));
        let id = engine
            .submit_configured(
                vec![source.clone()],
                false,
                Some(request()),
                None,
                template.clone(),
                false,
            )
            .job_id
            .unwrap();
        let item = &completed(&engine, id)[0];
        assert_eq!(item.destination.as_ref(), Some(&preview));
        assert_eq!(
            (item.output_width.unwrap(), item.output_height.unwrap()),
            size
        );
        assert_eq!(fs::read(competitor).unwrap(), b"keep");
    }
    assert_eq!(fs::read(source).unwrap(), PNG);
    workspace.assert_clean();
}

#[test]
fn invalid_preferences_are_rejected_and_strong_is_scoped_to_one_submission() {
    use plims_core::catalog::Action;
    use plims_core::images::{Geometry, ImageExport, MetadataPolicy};

    let workspace = Workspace::new();
    let source = workspace.input("profile.png", PNG);
    let state_dir = workspace.journal.to_str().unwrap();
    for (workers, memory) in [(0, 256), (5, 256), (1, 63), (2, 513)] {
        let engine = DesktopEngine::configured(state_dir.into(), workers, memory);
        assert_eq!(
            engine.submit(vec![source.clone()], true).error.as_deref(),
            Some("invalid_limits")
        );
    }
    let engine = DesktopEngine::configured(state_dir.into(), 1, 64);
    let invalid = engine.submit_configured(
        vec![source.clone()],
        true,
        None,
        None,
        Some("../x.{ext}".into()),
        false,
    );
    assert_eq!(invalid.error.as_deref(), Some("invalid_template"));
    let invalid = engine.submit_configured(
        vec![source.clone()],
        true,
        None,
        Some("relative".into()),
        None,
        false,
    );
    assert_eq!(invalid.error.as_deref(), Some("invalid_destination"));
    assert!(engine.session.lock().unwrap().jobs.is_empty());
    let options = ImageExport {
        operation: ExportOperation::Optimize,
        target: None,
        geometry: Geometry::Original,
        quality: None,
        background: None,
        metadata: MetadataPolicy::StripExif,
        fit: None,
        adaptive: false,
    };
    for strong in [true, false] {
        let request = DesktopExport {
            options,
            output_directory: None,
        };
        let id = engine
            .submit_configured(
                vec![source.clone()],
                true,
                Some(request),
                None,
                None,
                strong,
            )
            .job_id
            .unwrap();
        let job = engine.session.lock().unwrap().jobs[&id].clone();
        let report = job.wait();
        assert_eq!(report.limits.workers, 1);
        assert_eq!(report.limits.decode.memory, 64 * 1024 * 1024);
        let Action::Export { options } = report.plan.steps.last().unwrap() else {
            panic!("missing image export")
        };
        assert_eq!(options.quality, strong.then_some(60));
        let result = &completed(&engine, id)[0];
        assert!(matches!(result.status.as_str(), "published" | "skipped"));
    }
    assert_eq!(fs::read(source).unwrap(), PNG);
    workspace.assert_clean();
}

#[test]
fn batch_preview_and_commit_preserve_literal_directories_and_reject_link_escapes() {
    let workspace = Workspace::new();
    let engine = workspace.engine();
    let source = workspace.input("photo.png", PNG);
    let output = workspace.directory.join("out");
    fs::create_dir(&output).unwrap();
    let export = |folder: &str| BatchExport {
        video: None,
        request: None,
        output_directory: Some(output.to_str().unwrap().into()),
        name_template: Some("small/{name}-{width}.{ext}".into()),
        relative_directory: folder.into(),
        strong: false,
    };
    let folder = "旅行/{width}/north/summer/photos";
    let planner = BatchPlanner::new(128);
    let first = planner
        .preview(source.clone(), export(folder))
        .path
        .unwrap();
    let second = planner
        .preview(source.clone(), export(folder))
        .path
        .unwrap();
    assert_eq!(
        Path::new(&first),
        output.join(folder).join("small/photo-3.webp")
    );
    assert_eq!(
        Path::new(&second),
        output.join(folder).join("small/photo-3-1.webp")
    );
    assert_eq!(fs::read_dir(&output).unwrap().count(), 0);
    fs::create_dir_all(Path::new(&first).parent().unwrap()).unwrap();
    fs::write(&first, b"competitor").unwrap();
    let id = engine
        .submit_batch_item(source.clone(), export(folder))
        .job_id
        .unwrap();
    assert_eq!(
        completed(&engine, id)[0].destination.as_ref(),
        Some(&second)
    );
    assert_eq!(fs::read(&first).unwrap(), b"competitor");
    for invalid in ["/tmp", "../", "sub/../other", "x//y", "./outside", "a\\b"] {
        let response = engine.submit_batch_item(source.clone(), export(invalid));
        assert_eq!(response.error.as_deref(), Some("invalid_destination"));
    }
    symlink(&workspace.directory, output.join("escape")).unwrap();
    assert_eq!(
        planner
            .preview(source.clone(), export("escape"))
            .error
            .as_deref(),
        Some("invalid_destination")
    );
    let id = engine
        .submit_batch_item(source.clone(), export("escape"))
        .job_id
        .unwrap();
    assert_eq!(completed(&engine, id)[0].status, "failed");
    assert!(!workspace.directory.join("small").exists());
    assert_eq!(fs::read(source).unwrap(), PNG);
    workspace.assert_clean();
}

#[test]
fn automatic_exports_share_the_queue_and_exclude_custom_outputs_from_discovery() {
    let workspace = Workspace::new();
    let engine = workspace.engine();
    let source = workspace.input("watch.png", PNG);
    let id = engine
        .submit_automatic(
            vec![source.clone()],
            BatchExport {
                request: None,
                output_directory: None,
                name_template: Some("{name}-ready.{ext}".into()),
                strong: false,
                relative_directory: String::new(),
                video: None,
            },
        )
        .job_id
        .unwrap();
    let report = engine.session.lock().unwrap().jobs[&id].report();
    assert_eq!(report.origin, Origin::Automatic);
    let output = workspace.directory.join("watch-ready.webp");
    assert_eq!(
        completed(&engine, id)[0].destination.as_deref(),
        output.to_str()
    );
    #[cfg(target_os = "macos")]
    {
        let mut scan =
            plims_core::discovery::Discovery::new(vec![workspace.directory.clone()], vec![]);
        let mut found = Vec::new();
        while !scan.is_done() {
            found.extend(scan.next_page(32).into_iter().map(|item| item.source));
        }
        assert_eq!(found, [PathBuf::from(&source)]);
    }
    assert_eq!(fs::read(source).unwrap(), PNG);
    workspace.assert_clean();
}
