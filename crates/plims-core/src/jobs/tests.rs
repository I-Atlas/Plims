use super::*;
use crate::catalog::Format;
use crate::catalog::{Action, Binding, Inputs, Preset, Trigger};
use crate::images::IMAGE_CODECS;
use crate::inspect;
use std::fs;
use std::sync::mpsc;
use std::time::Duration;
use tempfile::{TempDir, tempdir};

const PNG: &[u8] = include_bytes!("../../../../specs/fixtures/corners.png");
const PORTRAIT: &[u8] = include_bytes!("../../../../specs/fixtures/portrait.png");
const CORRUPT: &[u8] = include_bytes!("../../../../specs/fixtures/corrupt.png");
const COPY: Selection<'static> = Selection::Id("copy");
const WAIT: Duration = Duration::from_secs(10);

fn catalog() -> Catalog {
    Catalog {
        schema: 1,
        revision: 1,
        presets: vec![Preset {
            id: "copy".into(),
            name: "Lossless copy".into(),
            revision: 1,
            input: Inputs::One(Format::Png),
            steps: vec![
                Action::Inspect {},
                Action::Convert {
                    format: Format::Png,
                },
            ],
        }],
        bindings: [Trigger::Drop, Trigger::Shortcut, Trigger::Automatic]
            .into_iter()
            .map(|trigger| Binding {
                trigger,
                preset: "copy".into(),
            })
            .collect(),
    }
}

struct Workspace {
    input: TempDir,
    state: TempDir,
    out: TempDir,
}

impl Workspace {
    fn new() -> Self {
        Self {
            input: tempdir().unwrap(),
            state: tempdir().unwrap(),
            out: tempdir().unwrap(),
        }
    }

    fn image(&self, parent: &str, data: &[u8]) -> PathBuf {
        let folder = self.input.path().join(parent);
        fs::create_dir_all(&folder).unwrap();
        let path = folder.join("фото.png");
        fs::write(&path, data).unwrap();
        path
    }

    fn engine(&self, limits: Limits) -> Engine {
        Engine::new(limits, self.state.path().into()).unwrap()
    }

    fn observed(
        &self,
        limits: Limits,
        observe: impl Fn(usize, Phase) + Send + Sync + 'static,
    ) -> Engine {
        Engine::start(Queue {
            limits,
            state_dir: self.state.path().into(),
            work: Mutex::default(),
            ready: Condvar::new(),
            observe: Box::new(observe),
        })
        .unwrap()
    }

    fn destination(&self) -> Destination {
        Destination::Directory(self.out.path().into())
    }

    fn check_cleanup(&self, outputs: usize) {
        assert_eq!(fs::read_dir(self.state.path()).unwrap().count(), 0);
        assert_eq!(fs::read_dir(self.out.path()).unwrap().count(), outputs);
    }
}

#[test]
fn validate_the_whole_pipeline_and_explain_unavailable_formats() {
    let mut c = catalog();
    let expected = c.resolve(COPY).unwrap();
    for selection in [
        Selection::Name("Lossless copy"),
        Selection::Trigger(Trigger::Automatic),
        Selection::Trigger(Trigger::Drop),
        Selection::Trigger(Trigger::Shortcut),
    ] {
        assert_eq!(c.resolve(selection).unwrap(), expected);
    }
    for format in [Format::Png, Format::Jpeg, Format::Webp] {
        assert!(
            IMAGE_CODECS
                .iter()
                .any(|c| c.format == format && c.read && c.write)
        );
    }
    assert!(RecipeError::Unavailable.to_string().contains("select PNG"));
    for (action, error) in [
        (
            Action::Convert {
                format: Format::Mp4,
            },
            RecipeError::Incompatible,
        ),
        (
            Action::Convert {
                format: Format::Jpeg,
            },
            RecipeError::InvalidExport,
        ),
        (
            Action::Include {
                preset: "ghost".into(),
            },
            RecipeError::UnknownPreset,
        ),
    ] {
        c.presets[0].steps[1] = action;
        assert_eq!(c.resolve(COPY), Err(error));
    }
    c.presets[0].steps = vec![Action::Optimize {}, Action::Inspect {}];
    assert_eq!(c.resolve(COPY), Err(RecipeError::Conflict));
    for raw in [
        r#"{"op":"run_shell"}"#,
        r#"{"op":"optimize","flags":"-i"}"#,
        r#"{"op":"inspect","command":"noop"}"#,
        r#"{"op":"convert","format":"png","flags":"-i"}"#,
    ] {
        assert!(serde_json::from_str::<Action>(raw).is_err());
    }
    c.presets[0].steps = vec![Action::Include {
        preset: "inner".into(),
    }];
    c.presets.push(Preset {
        name: "Nested".into(),
        id: "inner".into(),
        steps: vec![Action::Include {
            preset: "copy".into(),
        }],
        ..c.presets[0].clone()
    });
    let dirs = Workspace::new();
    let engine = dirs.engine(Limits::default());
    let job = engine.submit(
        Origin::Cli,
        vec![dirs.image("a", PNG)],
        &c,
        COPY,
        dirs.destination(),
    );
    assert!(matches!(job, Err(SubmitError::Recipe(RecipeError::Cycle))));
    dirs.check_cleanup(0);
}

#[test]
fn atomic_catalog_and_queued_revision() {
    let dirs = Workspace::new();
    let path = dirs.input.path().join("catalog.json");
    let source = dirs.image("a", PNG);
    let mut c = catalog();
    c.save(&path).unwrap();
    let incomplete = tempfile::NamedTempFile::new_in(dirs.input.path()).unwrap();
    fs::write(incomplete.path(), b"{").unwrap();
    let original = Catalog::load(&path).unwrap();
    let (signal, pause) = mpsc::channel();
    let pause = Mutex::new(pause);
    let engine = dirs.observed(
        Limits {
            workers: 1,
            ..Limits::default()
        },
        move |index, phase| {
            if index == 0 && phase == Phase::Processing {
                let _ = pause.lock().unwrap().recv_timeout(WAIT);
            }
        },
    );
    let job = engine
        .submit(
            Origin::Cli,
            vec![source.clone(), source.clone()],
            &original,
            COPY,
            Destination::Sibling,
        )
        .unwrap();
    c.revision += 1;
    c.presets[0].revision += 1;
    c.presets[0].steps = vec![Action::Inspect {}];
    c.save(&path).unwrap();
    let queued = job.report().items[1].phase;
    signal.send(()).unwrap();
    assert_eq!(queued, Phase::Queued);
    let result = job.wait();
    assert_eq!(result.plan.revision, 1);
    assert!(
        result
            .items
            .iter()
            .all(|i| matches!(i.outcome, Some(Outcome::Published { .. })))
    );
    assert!(source.with_file_name("фото.plims.png").is_file());
    let next = engine
        .submit(
            Origin::Drop,
            vec![source],
            &Catalog::load(&path).unwrap(),
            COPY,
            Destination::Sibling,
        )
        .unwrap()
        .wait();
    assert_ne!(result.id, next.id);
    assert_eq!(next.plan.revision, 2);
    assert_eq!(next.items[0].outcome, Some(Outcome::Inspected));
}

#[test]
fn mixed_batch_keeps_order_and_competing_files() {
    let dirs = Workspace::new();
    let sources = vec![
        dirs.image("north", PNG),
        dirs.image("bad", CORRUPT),
        dirs.image("south", PORTRAIT),
    ];
    let competitor = dirs.out.path().join("фото.plims.png");
    fs::write(&competitor, b"existing").unwrap();
    // Hold the first input until both later items are terminal.
    let (release, gate) = mpsc::channel();
    let gate = Mutex::new(gate);
    let engine = dirs.observed(Limits::default(), move |index, phase| {
        if index == 0 && phase == Phase::Inspecting {
            let _ = gate.lock().unwrap().recv_timeout(WAIT);
        }
    });
    let job = engine
        .submit(
            Origin::Shortcut,
            sources.clone(),
            &catalog(),
            COPY,
            dirs.destination(),
        )
        .unwrap();
    let (partial, timeout) = job
        .0
        .changed
        .wait_timeout_while(job.0.report.lock().unwrap(), WAIT, |report| {
            report.progress().0 < 2
        })
        .unwrap();
    assert!(!timeout.timed_out());
    assert!(partial.items[0].outcome.is_none());
    assert!(partial.items[0].info.is_none());
    assert_eq!(partial.items[0].progress, Progress::Indeterminate);
    drop(partial);
    release.send(()).unwrap();
    let mut report = job.wait();
    job.cancel();
    assert_eq!(report.progress(), (3, 3));
    let failure = Outcome::Failed(OutputError::Media(MediaError::Corrupt));
    assert_eq!(report.items[1].outcome, Some(failure));
    assert_eq!(report.items[1].info, None);
    for (i, data) in [PNG, CORRUPT, PORTRAIT].into_iter().enumerate() {
        assert_eq!(report.items[i].source, sources[i]);
        assert_eq!(fs::read(&sources[i]).unwrap(), data);
    }
    assert_eq!(fs::read(competitor).unwrap(), b"existing");
    dirs.check_cleanup(3);
    for (index, width) in [(2, 2), (0, 3)] {
        report.finish(index, Outcome::Cancelled);
        let Some(Outcome::Published {
            path, info: output, ..
        }) = &report.items[index].outcome
        else {
            panic!("missing successful publication");
        };
        let info = inspect(path).unwrap();
        assert_eq!(info.width, width);
        assert!(info.transparent);
        assert_eq!(info, *output);
        assert_eq!(
            report.items[index].outcome,
            job.report().items[index].outcome
        );
    }
}

#[test]
fn racing_independent_engines_claim_two_names() {
    let dirs = Workspace::new();
    let barrier = Arc::new((Mutex::new(0), Condvar::new()));
    let start = |name, pixels| {
        let barrier = barrier.clone();
        let engine = dirs.observed(Limits::default(), move |_, phase| {
            if phase == Phase::Committing {
                let (count, ready) = &*barrier;
                let mut n = count.lock().unwrap();
                *n += 1;
                ready.notify_all();
                drop(ready.wait_timeout_while(n, WAIT, |n| *n < 2).unwrap());
            }
        });
        let job = engine
            .submit(
                Origin::Cli,
                vec![dirs.image(name, pixels)],
                &catalog(),
                COPY,
                dirs.destination(),
            )
            .unwrap();
        (engine, job)
    };
    let (_first, a) = start("a", PNG);
    let (_second, b) = start("b", PORTRAIT);
    for (job, width) in [(a, 3), (b, 2)] {
        let report = job.wait();
        let Some(Outcome::Published { path, .. }) = &report.items[0].outcome else {
            panic!("expected unique destination");
        };
        assert_eq!(inspect(path).unwrap().width, width);
    }
    assert_eq!(*barrier.0.lock().unwrap(), 2);
    dirs.check_cleanup(2);
}

#[test]
fn queued_and_active_cancellation_leave_an_independent_job_intact() {
    let dirs = Workspace::new();
    let path = dirs.image("a", PNG);
    let (entered, ready) = mpsc::channel();
    let (resume, gate) = mpsc::channel();
    let gate = Mutex::new(gate);
    let held = AtomicBool::new(false);
    let limits = Limits {
        workers: 1,
        queued: 2,
        ..Limits::default()
    };
    let engine = dirs.observed(limits, move |_, phase| {
        if phase == Phase::Committing && !held.swap(true, Ordering::Relaxed) {
            entered.send(()).unwrap();
            let _ = gate.lock().unwrap().recv_timeout(WAIT);
        }
    });
    let submit = |n| {
        engine.submit(
            Origin::Cli,
            vec![path.clone(); n],
            &catalog(),
            COPY,
            dirs.destination(),
        )
    };
    let a = submit(2).unwrap();
    ready.recv_timeout(WAIT).unwrap();
    let b = submit(1).unwrap();
    let excess = submit(1);
    a.cancel();
    a.cancel();
    resume.send(()).unwrap();
    assert!(matches!(excess, Err(SubmitError::Capacity)));
    let report = a.wait();
    assert_eq!(report.items[1].attempts, 0);
    assert!(
        report
            .items
            .iter()
            .all(|item| item.outcome == Some(Outcome::Cancelled))
    );
    let other = b.wait();
    assert!(matches!(
        other.items[0].outcome,
        Some(Outcome::Published { .. })
    ));
    assert!(engine.queue.work.lock().unwrap().running.is_empty());
    drop(engine);
    dirs.check_cleanup(1);
    assert_eq!(fs::read(path).unwrap(), PNG);
}

#[test]
fn timeout_retry_and_temporary_limits_never_publish() {
    let dirs = Workspace::new();
    let source = dirs.image("input", PNG);
    let timeout = Duration::from_millis(1);
    let slow = Limits {
        decode: DecodeLimits {
            timeout,
            ..DecodeLimits::default()
        },
        retries: 2,
        ..Limits::default()
    };
    let run = |engine: Engine, destination| {
        engine
            .submit(
                Origin::Cli,
                vec![source.clone()],
                &catalog(),
                COPY,
                destination,
            )
            .unwrap()
            .wait()
            .items
            .remove(0)
    };
    let engine = dirs.observed(slow, move |_, _| thread::sleep(timeout * 2));
    let timed = run(engine, dirs.destination());
    assert_eq!(timed.attempts, 3);
    assert_eq!(
        timed.outcome,
        Some(Outcome::Failed(OutputError::Media(MediaError::Timeout)))
    );
    let small = Limits {
        temporary_bytes: 1,
        ..Limits::default()
    };
    let failed = run(dirs.engine(small), dirs.destination());
    assert_eq!(
        failed.outcome,
        Some(Outcome::Failed(OutputError::TemporaryLimit))
    );
    let in_place = run(
        dirs.engine(Limits::default()),
        Destination::Directory(source.clone()),
    );
    assert_eq!(
        in_place.outcome,
        Some(Outcome::Failed(OutputError::InvalidDestination))
    );
    dirs.check_cleanup(0);
    assert_eq!(fs::read(source).unwrap(), PNG);
}

#[test]
fn every_route_has_the_same_observed_result() {
    let dirs = Workspace::new();
    let engine = dirs.engine(Limits::default());
    let sources = vec![
        dirs.image("a", PNG).canonicalize().unwrap(),
        dirs.image("b", CORRUPT).canonicalize().unwrap(),
    ];
    let mut expected = None;
    for origin in [
        Origin::Drop,
        Origin::Shortcut,
        Origin::Automatic,
        Origin::Cli,
        Origin::Mcp,
    ] {
        let report = engine
            .submit(
                origin,
                sources.clone(),
                &catalog(),
                COPY,
                dirs.destination(),
            )
            .unwrap()
            .wait();
        let Some(Outcome::Published { path, change, info }) = &report.items[0].outcome else {
            panic!("expected lossless PNG");
        };
        let fields = (
            inspect(path).unwrap(),
            *change,
            info.bytes,
            report.items[1].outcome.clone(),
        );
        assert_eq!(&fields, expected.get_or_insert(fields.clone()));
    }
    dirs.check_cleanup(5);
}

#[test]
fn larger_optimization_is_skipped_but_explicit_output_survives() {
    const TINY: &[u8] = include_bytes!("../../../../specs/fixtures/tiny.png");
    let dirs = Workspace::new();
    let source = dirs.image("a", TINY);
    let mut optimize = catalog();
    optimize.presets[0].steps = vec![Action::Optimize {}];
    let run = |recipe: &Catalog, cap| {
        let limits = Limits {
            temporary_bytes: cap,
            ..Limits::default()
        };
        dirs.engine(limits)
            .submit(
                Origin::Cli,
                vec![source.clone()],
                recipe,
                COPY,
                dirs.destination(),
            )
            .unwrap()
            .wait()
            .items
            .remove(0)
            .outcome
            .unwrap()
    };
    let Outcome::Published { path, info, change } = run(&catalog(), 1024) else {
        panic!("no lossless copy");
    };
    let bytes = info.bytes;
    let growth = bytes.checked_sub(TINY.len() as u64).unwrap();
    assert!(growth > 0);
    assert_eq!(change, SizeChange::Increased(growth));
    assert_eq!(
        run(&optimize, bytes),
        Outcome::SkippedLarger { increase: growth }
    );
    assert_eq!(
        run(&catalog(), bytes - 1),
        Outcome::Failed(OutputError::TemporaryLimit)
    );
    assert_eq!(inspect(&path).unwrap().bytes, bytes);
    assert_eq!(fs::read(source).unwrap(), TINY);
    dirs.check_cleanup(1);
}

#[cfg(unix)]
#[test]
fn denied_destination_leaves_no_stage_or_output() {
    use std::os::unix::fs::PermissionsExt;
    let dirs = Workspace::new();
    let source = dirs.image("a", PNG);
    let path = dirs.out.path();
    let previous = fs::metadata(path).unwrap().permissions();
    fs::set_permissions(path, fs::Permissions::from_mode(0o500)).unwrap();
    let engine = dirs.engine(Limits::default());
    let report = engine
        .submit(
            Origin::Cli,
            vec![source.clone()],
            &catalog(),
            COPY,
            dirs.destination(),
        )
        .unwrap()
        .wait();
    fs::set_permissions(path, previous).unwrap();
    assert_eq!(
        report.items[0].outcome,
        Some(Outcome::Failed(OutputError::Write))
    );
    assert_eq!(fs::read(source).unwrap(), PNG);
    dirs.check_cleanup(0);
}

#[cfg(unix)]
#[test]
fn a_replaced_stage_is_neither_published_nor_unlinked() {
    let dirs = Workspace::new();
    let source = dirs.image("a", PNG);
    let out = dirs.out.path().to_owned();
    let engine = dirs.observed(Limits::default(), move |_, phase| {
        if phase == Phase::Committing {
            let path = fs::read_dir(&out).unwrap().next().unwrap().unwrap().path();
            fs::remove_file(&path).unwrap();
            fs::write(&path, b"another writer").unwrap();
        }
    });
    let job = engine
        .submit(
            Origin::Cli,
            vec![source.clone()],
            &catalog(),
            COPY,
            dirs.destination(),
        )
        .unwrap();
    assert_eq!(
        job.wait().items[0].outcome,
        Some(Outcome::Failed(OutputError::Verification))
    );
    let replacement = fs::read_dir(dirs.out.path())
        .unwrap()
        .next()
        .unwrap()
        .unwrap()
        .path();
    assert_eq!(fs::read(replacement).unwrap(), b"another writer");
    assert_eq!(fs::read(source).unwrap(), PNG);
    dirs.check_cleanup(1);
}

#[test]
fn shutdown_cancels_staged_and_waiting_work_and_joins_workers() {
    let dirs = Workspace::new();
    let path = dirs.image("a", PNG);
    let (entered, ready) = mpsc::channel();
    let (release, gate) = mpsc::channel();
    let gate = Mutex::new(gate);
    let engine = dirs.observed(
        Limits {
            workers: 1,
            ..Limits::default()
        },
        move |_, phase| {
            if phase == Phase::Verifying {
                entered.send(()).unwrap();
                let _ = gate.lock().unwrap().recv_timeout(WAIT);
            }
        },
    );
    let job = engine
        .submit(
            Origin::Cli,
            vec![path.clone(); 2],
            &catalog(),
            COPY,
            dirs.destination(),
        )
        .unwrap();
    ready.recv_timeout(WAIT).unwrap();
    let shutdown = thread::spawn(move || drop(engine));
    let (report, timeout) = job
        .0
        .changed
        .wait_timeout_while(job.0.report.lock().unwrap(), WAIT, |report| {
            report.items[1].outcome.is_none()
        })
        .unwrap();
    drop(report);
    release.send(()).unwrap();
    shutdown.join().unwrap();
    assert!(!timeout.timed_out());
    assert!(
        job.wait()
            .items
            .iter()
            .all(|i| i.outcome == Some(Outcome::Cancelled))
    );
    assert!(job.0.queue.upgrade().is_none());
    dirs.check_cleanup(0);
    assert_eq!(fs::read(path).unwrap(), PNG);
}

#[test]
fn worker_and_queue_configuration_boundaries() {
    let dirs = Workspace::new();
    for (workers, queued, valid) in [
        (0, 0, false),
        (1, 0, true),
        (16, 4096, true),
        (17, 1, false),
        (1, 4097, false),
    ] {
        let engine = Engine::new(
            Limits {
                workers,
                queued,
                ..Limits::default()
            },
            dirs.state.path().into(),
        );
        assert_eq!(engine.is_ok(), valid);
    }
}

#[test]
fn catalog_limits_and_interrupted_publish_preserve_previous_revision() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("catalog.json");
    let mut c = catalog();
    c.presets[0].steps = vec![Action::Inspect {}; 64];
    assert_eq!(c.resolve(COPY).unwrap().steps.len(), 64);
    c.save(&path).unwrap();
    let previous = fs::read(&path).unwrap();
    c.presets[0].steps.push(Action::Inspect {});
    assert_eq!(c.resolve(COPY), Err(RecipeError::TooLarge));
    c.presets[0].steps.pop();
    c.presets[0].name.push_str(&"x".repeat(1024 * 1024));
    assert_eq!(c.save(&path), Err(RecipeError::TooLarge));
    assert_eq!(fs::read(&path).unwrap(), previous);
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 1);
    let mut exact = previous;
    exact.resize(1024 * 1024, b' ');
    fs::write(&path, &exact).unwrap();
    assert!(Catalog::load(&path).is_ok());
    exact.push(b' ');
    fs::write(&path, &exact).unwrap();
    assert!(matches!(Catalog::load(&path), Err(RecipeError::TooLarge)));
}

const WEB_READY: Selection<'static> = Selection::Id("web-ready");

#[test]
fn web_ready_resolves_to_the_same_bounded_conversion_for_drop_name_and_id() {
    let mut catalog = Catalog::builtin();
    let plan = catalog.resolve(WEB_READY).unwrap();
    assert_eq!(catalog.resolve(Selection::Name("Web ready")).unwrap(), plan);
    assert_eq!(
        catalog.resolve(Selection::Trigger(Trigger::Drop)).unwrap(),
        plan
    );
    assert_eq!(plan.inputs, [Format::Png, Format::Jpeg]);
    assert_eq!(
        plan.steps,
        [
            Action::Inspect {},
            Action::ResizeToFit {
                max_width: 1920,
                max_height: 1920,
                allow_upscale: false,
                preserve_alpha: true,
            },
            Action::Convert {
                format: Format::Webp
            },
        ]
    );
    for (max_width, max_height, allow_upscale, preserve_alpha) in [
        (0, 1920, false, true),
        (1920, 1921, false, true),
        (1920, 1920, true, true),
        (1920, 1920, false, false),
    ] {
        catalog.presets[0].steps[1] = Action::ResizeToFit {
            max_width,
            max_height,
            allow_upscale,
            preserve_alpha,
        };
        assert_eq!(catalog.resolve(WEB_READY), Err(RecipeError::InvalidFit));
    }
    catalog.presets[0].steps.remove(1);
    assert_eq!(catalog.resolve(WEB_READY), Err(RecipeError::Conflict));
}

#[test]
fn a_resolved_fit_controls_the_export_and_actual_metadata() {
    let dirs = Workspace::new();
    let source = dirs.image("source", PNG);
    let mut catalog = Catalog::builtin();
    catalog.presets[0].steps[1] = Action::ResizeToFit {
        max_width: 2,
        max_height: 2,
        allow_upscale: false,
        preserve_alpha: true,
    };
    let engine = dirs.engine(Limits::default());
    let job = engine
        .submit(
            Origin::Cli,
            vec![source.clone()],
            &catalog,
            WEB_READY,
            dirs.destination(),
        )
        .unwrap();
    catalog.presets.clear();
    let report = job.wait();
    let Some(Outcome::Published { path, info, change }) = &report.items[0].outcome else {
        panic!("no verified WebP: {:?}", report.items[0]);
    };
    let original = report.items[0].info.unwrap();
    assert_eq!((original.width, original.height), (3, 2));
    assert_eq!((info.width, info.height), (2, 1));
    assert_eq!(info.media_type, "image/webp");
    assert!(info.transparent);
    assert_eq!(info.bytes, fs::metadata(path).unwrap().len());
    assert_eq!(*change, SizeChange::measure(original.bytes, info.bytes));
    assert_eq!(fs::read(source).unwrap(), PNG);
    dirs.check_cleanup(1);
}

#[test]
fn corrupt_staged_webp_fails_the_job_and_leaves_no_output() {
    let dirs = Workspace::new();
    let source = dirs.image("source", PNG);
    let out = dirs.out.path().to_owned();
    let engine = dirs.observed(Limits::default(), move |_, phase| {
        if phase == Phase::Verifying {
            let path = fs::read_dir(&out).unwrap().next().unwrap().unwrap().path();
            let mut data = fs::read(&path).unwrap();
            // Keep the correct byte count and RIFF header, invalidate the VP8L signature.
            data[20] = 0;
            fs::write(path, data).unwrap();
        }
    });
    let report = engine
        .submit(
            Origin::Cli,
            vec![source.clone()],
            &Catalog::builtin(),
            WEB_READY,
            dirs.destination(),
        )
        .unwrap()
        .wait();
    assert_eq!(
        report.items[0].outcome,
        Some(Outcome::Failed(OutputError::Verification))
    );
    assert_eq!(fs::read(source).unwrap(), PNG);
    dirs.check_cleanup(0);
}

#[test]
fn verified_webp_never_replaces_a_competitor_and_respects_the_staging_limit() {
    let dirs = Workspace::new();
    let source = dirs.image("source", PNG);
    let competitor = dirs.out.path().join("фото.plims.webp");
    fs::write(&competitor, b"existing").unwrap();
    let run = |cap| {
        let engine = dirs.engine(Limits {
            temporary_bytes: cap,
            ..Limits::default()
        });
        engine
            .submit(
                Origin::Cli,
                vec![source.clone()],
                &Catalog::builtin(),
                WEB_READY,
                dirs.destination(),
            )
            .unwrap()
            .wait()
            .items
            .remove(0)
            .outcome
            .unwrap()
    };
    assert_eq!(run(1), Outcome::Failed(OutputError::TemporaryLimit));
    dirs.check_cleanup(1);
    let Outcome::Published { path, .. } = run(4096) else {
        panic!("no WebP")
    };
    assert_eq!(path.file_name().unwrap(), "фото.plims-1.webp");
    assert_eq!(fs::read(competitor).unwrap(), b"existing");
    assert_eq!(fs::read(source).unwrap(), PNG);
    dirs.check_cleanup(2);
}

#[cfg(unix)]
#[test]
fn nested_collision_preview_is_read_only_and_link_swap_cannot_escape_the_root() {
    use std::os::unix::fs::symlink;
    let dirs = Workspace::new();
    let source = dirs.image("one", PNG);
    let output = dirs.out.path().canonicalize().unwrap();
    let dest = Destination::configured(
        Some(output.clone()),
        Some("images/ready/{name}-optimized.{ext}"),
    )
    .unwrap();
    let preview = || dest.preview(&source, Format::Png, 3, 2);
    let name = output.join("images/ready/фото-optimized.png");
    assert_eq!(preview().unwrap(), name);
    dirs.check_cleanup(0);
    fs::create_dir_all(name.parent().unwrap()).unwrap();
    fs::write(&name, b"existing").unwrap();
    assert_eq!(
        preview().unwrap(),
        output.join("images/ready/фото-optimized-1.png")
    );

    // Swap an existing component after encoding, before the final link claim.
    let outside = tempdir().unwrap();
    let target = outside.path().to_path_buf();
    let root = output.clone();
    let engine = dirs.observed(Limits::default(), move |_, phase| {
        if phase == Phase::Committing {
            fs::rename(root.join("images"), root.join("original")).unwrap();
            symlink(&target, root.join("images")).unwrap();
        }
    });
    let job = engine
        .submit(
            Origin::Drop,
            vec![source.clone()],
            &catalog(),
            COPY,
            dest.clone(),
        )
        .unwrap();
    assert_eq!(
        job.wait().items[0].outcome,
        Some(Outcome::Failed(OutputError::InvalidDestination))
    );
    assert_eq!(preview(), Err(OutputError::InvalidDestination));
    assert_eq!(
        fs::read(output.join("original/ready/фото-optimized.png")).unwrap(),
        b"existing"
    );
    assert_eq!(fs::read_dir(outside.path()).unwrap().count(), 0);
    assert_eq!(fs::read(source).unwrap(), PNG);
    dirs.check_cleanup(2);
}

#[cfg(unix)]
#[test]
fn replacing_a_destination_with_an_alias_to_the_same_stage_invalidates_publication() {
    use std::os::unix::fs::symlink;
    let dirs = Workspace::new();
    let source = dirs.image("one", PNG);
    let output = dirs.out.path().join("chosen");
    let moved = dirs.out.path().join("moved");
    fs::create_dir(&output).unwrap();
    let dest = Destination::configured(Some(output.clone()), Some("images/{name}.{ext}")).unwrap();
    let other = moved.clone();
    let engine = dirs.observed(Limits::default(), move |_, phase| {
        if phase == Phase::Committing {
            fs::rename(&output, &other).unwrap();
            symlink(&other, &output).unwrap();
        }
    });
    let job = engine
        .submit(Origin::Drop, vec![source.clone()], &catalog(), COPY, dest)
        .unwrap();
    assert_eq!(
        job.wait().items[0].outcome,
        Some(Outcome::Failed(OutputError::InvalidDestination))
    );
    assert_eq!(fs::read_dir(&moved).unwrap().count(), 0);
    assert_eq!(fs::read(source).unwrap(), PNG);
    dirs.check_cleanup(2);
}

#[test]
fn stalled_write_and_disk_full_are_isolated_to_the_affected_batch_item() {
    let dirs = Workspace::new();
    let a = dirs.image("a", PNG);
    let b = dirs.image("b", PORTRAIT);
    let (entered, stalled) = mpsc::channel();
    let (release, resume) = mpsc::channel();
    let resume = Mutex::new(resume);
    let engine = dirs.observed(Limits::default(), move |index, phase| {
        if index == 1 && phase == Phase::Processing {
            entered.send(()).unwrap();
            resume.lock().unwrap().recv_timeout(WAIT).unwrap();
            crate::output::FAIL_NEXT_WRITE.set(true);
        }
    });
    let job = engine
        .submit(
            Origin::Drop,
            vec![a.clone(), b.clone()],
            &catalog(),
            COPY,
            dirs.destination(),
        )
        .unwrap();
    stalled.recv_timeout(WAIT).unwrap();
    let other = engine
        .submit(
            Origin::Shortcut,
            vec![a.clone()],
            &catalog(),
            COPY,
            dirs.destination(),
        )
        .unwrap();
    assert!(matches!(
        other.wait().items[0].outcome,
        Some(Outcome::Published { .. })
    ));
    assert_eq!(job.report().items[1].outcome, None);
    release.send(()).unwrap();
    let report = job.wait();
    assert!(matches!(
        report.items[0].outcome,
        Some(Outcome::Published { .. })
    ));
    assert_eq!(
        report.items[1].outcome,
        Some(Outcome::Failed(OutputError::StorageFull))
    );
    dirs.check_cleanup(2);
    assert_eq!(fs::read(a).unwrap(), PNG);
    assert_eq!(fs::read(b).unwrap(), PORTRAIT);
}

#[test]
fn two_video_slots_leave_other_workers_free_and_cancel_cleans_stages() {
    use crate::video::{Acceleration, AudioMode, VideoEncoding, VideoExport};
    let workspace = Workspace::new();
    let (arrived, events) = mpsc::channel();
    let (release, blocked) = mpsc::channel();
    let blocked = Mutex::new(blocked);
    let engine = workspace.observed(
        Limits {
            workers: 3,
            ..Limits::default()
        },
        move |i, phase| {
            if phase == Phase::Processing && i > 0 {
                arrived.send(i).unwrap();
                blocked.lock().unwrap().recv_timeout(WAIT).unwrap();
            }
        },
    );
    let image = workspace.image("test", PNG);
    let video = Catalog::video_export(VideoExport {
        container: Format::Mp4,
        codec: VideoEncoding::H264,
        quality: 75,
        bitrate: None,
        long_edge: None,
        fps: None,
        audio: AudioMode::Keep,
        acceleration: Acceleration::Auto,
        optimize: false,
        fit: None,
    });
    let clips = engine
        .submit(
            Origin::Drop,
            vec![image.clone(); 4],
            &video,
            Selection::Id("video-export"),
            workspace.destination(),
        )
        .unwrap();
    // Row zero cannot be decoded as a movie. Two more rows will hold the
    // budget until cancellation. A subsequent image must still reach commit.
    events.recv_timeout(WAIT).unwrap();
    events.recv_timeout(WAIT).unwrap();
    let other = engine
        .submit(
            Origin::Drop,
            vec![image],
            &catalog(),
            COPY,
            workspace.destination(),
        )
        .unwrap();
    assert!(matches!(
        other.wait().items[0].outcome,
        Some(Outcome::Published { .. })
    ));
    assert_eq!(clips.report().items[3].phase, Phase::Queued);
    clips.cancel();
    for _ in 0..2 {
        release.send(()).unwrap();
    }
    let report = clips.wait();
    assert!(matches!(report.items[0].outcome, Some(Outcome::Failed(_))));
    assert!(
        report.items[1..]
            .iter()
            .all(|i| i.outcome == Some(Outcome::Cancelled))
    );
    workspace.check_cleanup(1);
}

#[cfg(target_os = "macos")]
#[test]
fn automatic_export_never_publishes_a_superseded_input() {
    for replace_at in [Phase::Inspecting, Phase::Committing] {
        let dirs = Workspace::new();
        let source = dirs.image("a", PNG).canonicalize().unwrap();
        let new = dirs.image("b", PORTRAIT);
        let path = source.clone();
        let engine = dirs.observed(Limits::default(), move |_, phase| {
            if phase == replace_at {
                fs::rename(&new, &path).unwrap();
            }
        });
        let report = engine
            .submit(
                Origin::Automatic,
                vec![source.clone()],
                &catalog(),
                COPY,
                dirs.destination(),
            )
            .unwrap()
            .wait();
        assert_eq!(
            report.items[0].outcome,
            Some(Outcome::Failed(OutputError::Media(MediaError::Read)))
        );
        assert_eq!(fs::read(source).unwrap(), PORTRAIT);
        dirs.check_cleanup(0);
    }
}
