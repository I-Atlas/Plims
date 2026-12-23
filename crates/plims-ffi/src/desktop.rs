//! One shared queue for the lifetime of the desktop app. The panel may detach
//! and reattach without cancelling work or owning any media buffers.

use std::collections::HashMap;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use crate::DesktopExport;
use plims_core::catalog::{Catalog, Format, RecipeError, Selection, Trigger};
use plims_core::images::{ExportOperation, by_type};
use plims_core::jobs::{Engine, Item, Job, Limits, Origin, Outcome, Phase, Progress, SubmitError};
use plims_core::output::{self, Destination};

// Keep unfinished jobs and undismissed results addressable. Refuse admission
// at the bound rather than evicting an item that the panel is still showing.
const MAX_RETAINED_JOBS: usize = 128;

#[derive(uniffi::Record)]
pub struct DesktopSubmission {
    pub job_id: Option<u64>,
    pub error: Option<String>,
}

#[derive(uniffi::Record)]
pub struct DesktopItem {
    pub index: u32,
    pub source: String,
    pub phase: String,
    pub status: String,
    pub progress: Option<f64>,
    pub input_bytes: Option<u64>,
    pub output_bytes: Option<u64>,
    pub destination: Option<String>,
    pub error: Option<String>,
    #[uniffi(default = None)]
    pub input_width: Option<u32>,
    #[uniffi(default = None)]
    pub input_height: Option<u32>,
    #[uniffi(default = None)]
    pub output_width: Option<u32>,
    #[uniffi(default = None)]
    pub output_height: Option<u32>,
    #[uniffi(default = None)]
    pub input_format: Option<Format>,
    #[uniffi(default = None)]
    pub output_format: Option<Format>,
    #[uniffi(default = None)]
    pub input_transparent: Option<bool>,
}

impl DesktopItem {
    fn from_item((index, item): (usize, Item)) -> Self {
        let phase = match item.phase {
            Phase::Queued => "queued",
            Phase::Inspecting => "inspecting",
            Phase::Processing => "processing",
            Phase::Verifying => "verifying",
            Phase::Committing => "committing",
            Phase::Finished => "finished",
        };
        let progress = match item.progress {
            Progress::Rows { completed, total } if total > 0 => {
                Some(f64::from(completed.min(total)) / f64::from(total))
            }
            _ => None,
        };
        let (status, output, destination, error) = match item.outcome {
            None => ("pending", None, None, None),
            Some(Outcome::Published { path, info, .. }) => (
                "published",
                Some(info),
                Some(path.to_string_lossy().into_owned()),
                None,
            ),
            Some(Outcome::Failed(error)) => ("failed", None, None, Some(error.code().to_owned())),
            Some(Outcome::Cancelled) => ("cancelled", None, None, None),
            Some(Outcome::SkippedLarger { .. } | Outcome::Inspected) => {
                ("skipped", None, None, None)
            }
        };
        Self {
            index: index as u32,
            source: item.source.to_string_lossy().into_owned(),
            phase: phase.into(),
            status: status.into(),
            progress,
            input_bytes: item.info.map(|info| info.bytes),
            output_bytes: output.map(|info| info.bytes),
            input_width: item.info.map(|info| info.width),
            input_height: item.info.map(|info| info.height),
            output_width: output.map(|info| info.width),
            output_height: output.map(|info| info.height),
            input_format: item
                .info
                .and_then(|info| by_type(info.media_type))
                .map(|codec| codec.format),
            output_format: output
                .and_then(|info| by_type(info.media_type))
                .map(|codec| codec.format),
            input_transparent: item.info.map(|info| info.transparent),
            destination,
            error,
        }
    }
}

struct Session {
    engine: Result<Engine, &'static str>,
    jobs: HashMap<u64, Job>,
}

fn start(state_dir: PathBuf, workers: u32, memory_mib: u32) -> Result<Engine, &'static str> {
    if !(1..=4).contains(&workers) || !(64..=512).contains(&memory_mib) {
        return Err("invalid_limits");
    }
    let mut limits = Limits {
        workers: workers as usize,
        ..Limits::default()
    };
    limits.decode.memory = memory_mib as usize * 1024 * 1024;
    // Recovery reads ownership records only in the host's private journal.
    let metadata = state_dir.symlink_metadata().map_err(|_| "storage_failed")?;
    if !state_dir.is_absolute() || !metadata.is_dir() || metadata.permissions().mode() & 0o022 != 0
    {
        return Err("storage_failed");
    }
    output::recover(&state_dir).map_err(|_| "storage_failed")?;
    Engine::new(limits, state_dir).map_err(|_| "worker_failed")
}

fn destination(
    directory: Option<String>,
    template: Option<&str>,
) -> Result<Destination, &'static str> {
    if directory
        .as_ref()
        .is_some_and(|path| !Path::new(path).is_absolute())
    {
        return Err("invalid_destination");
    }
    Destination::configured(directory.map(PathBuf::from), template).map_err(|error| error.code())
}

struct Submission {
    catalog: Catalog,
    selection: Selection<'static>,
    destination: Destination,
}

impl Submission {
    fn resolve(
        dropped: bool,
        request: Option<DesktopExport>,
        output_directory: Option<String>,
        name_template: Option<String>,
        strong: bool,
    ) -> Result<Self, &'static str> {
        let (catalog, selection, directory) = if let Some(mut request) = request {
            if strong && request.options.operation == ExportOperation::Optimize {
                request.options.quality = Some(60);
            }
            (
                Catalog::image_export(request.options),
                Selection::Id("image-export"),
                request.output_directory,
            )
        } else {
            let selection = if dropped {
                Selection::Trigger(Trigger::Drop)
            } else {
                Selection::Id("web-ready")
            };
            (Catalog::builtin(), selection, None)
        };
        let destination = destination(output_directory.or(directory), name_template.as_deref())?;
        Ok(Self {
            catalog,
            selection,
            destination,
        })
    }
}

/// Preview a sample name using the exact same template and conflict rules as publication.
#[uniffi::export]
pub fn output_name_preview(
    source: String,
    output_directory: Option<String>,
    name_template: Option<String>,
    format: Format,
    width: u32,
    height: u32,
) -> Option<String> {
    destination(output_directory, name_template.as_deref())
        .ok()?
        .preview(Path::new(&source), format, width, height)
        .ok()?
        .into_os_string()
        .into_string()
        .ok()
}

/// Advisory preview for the first input in a drag. Performs a bounded, local
/// decode, so callers must run it off the main thread.
#[uniffi::export]
pub fn desktop_output_preview(
    source: String,
    request: Option<DesktopExport>,
    output_directory: Option<String>,
    name_template: Option<String>,
) -> Option<String> {
    let source = Path::new(&source);
    let submission =
        Submission::resolve(true, request, output_directory, name_template, false).ok()?;
    let plan = submission.catalog.resolve(submission.selection).ok()?;
    let (format, width, height) = plan.image_output(plims_core::inspect(source).ok()?)?;
    submission
        .destination
        .preview(source, format, width, height)
        .ok()?
        .into_os_string()
        .into_string()
        .ok()
}

impl Session {
    fn submit(
        &mut self,
        paths: Vec<String>,
        dropped: bool,
        submission: Submission,
    ) -> Result<u64, &'static str> {
        let engine = self.engine.as_ref().map_err(|code| *code)?;
        if self.jobs.len() >= MAX_RETAINED_JOBS {
            return Err("capacity");
        }
        let origin = if dropped {
            Origin::Drop
        } else {
            Origin::Shortcut
        };
        let job = engine
            .submit(
                origin,
                paths.into_iter().map(PathBuf::from).collect(),
                &submission.catalog,
                submission.selection,
                submission.destination,
            )
            .map_err(|error| match error {
                SubmitError::Empty => "invalid_input",
                SubmitError::Capacity => "capacity",
                SubmitError::Recipe(RecipeError::InvalidExport) => "invalid_export",
                SubmitError::Recipe(RecipeError::Unavailable) => "unavailable_codec",
                SubmitError::Recipe(_) => "invalid_preset",
                SubmitError::Limits | SubmitError::Worker => "worker_failed",
            })?;
        let id = job.report().id;
        self.jobs.insert(id, job);
        Ok(id)
    }
}

#[derive(uniffi::Object)]
pub struct DesktopEngine {
    session: Mutex<Session>,
}

#[uniffi::export]
impl DesktopEngine {
    #[uniffi::constructor]
    pub fn new(state_dir: String) -> Arc<Self> {
        let defaults = Limits::default();
        Self::configured(
            state_dir,
            defaults.workers as u32,
            (defaults.decode.memory / (1024 * 1024)) as u32,
        )
    }

    #[uniffi::constructor]
    pub fn configured(state_dir: String, workers: u32, memory_mib: u32) -> Arc<Self> {
        Arc::new(Self {
            session: Mutex::new(Session {
                engine: start(state_dir.into(), workers, memory_mib),
                jobs: HashMap::new(),
            }),
        })
    }

    pub fn submit(&self, paths: Vec<String>, dropped: bool) -> DesktopSubmission {
        self.submit_request(paths, dropped, None)
    }

    pub fn submit_request(
        &self,
        paths: Vec<String>,
        dropped: bool,
        request: Option<DesktopExport>,
    ) -> DesktopSubmission {
        self.submit_configured(paths, dropped, request, None, None, false)
    }

    pub fn submit_configured(
        &self,
        paths: Vec<String>,
        dropped: bool,
        request: Option<DesktopExport>,
        output_directory: Option<String>,
        name_template: Option<String>,
        strong: bool,
    ) -> DesktopSubmission {
        let result = Submission::resolve(dropped, request, output_directory, name_template, strong)
            .and_then(|submission| {
                self.session
                    .lock()
                    .unwrap()
                    .submit(paths, dropped, submission)
            });
        match result {
            Ok(id) => DesktopSubmission {
                job_id: Some(id),
                error: None,
            },
            Err(code) => DesktopSubmission {
                job_id: None,
                error: Some(code.to_owned()),
            },
        }
    }

    /// Take an ordered snapshot without waiting for media processing.
    pub fn snapshot(&self, job_id: u64) -> Vec<DesktopItem> {
        let job = self.session.lock().unwrap().jobs.get(&job_id).cloned();
        let Some(job) = job else { return Vec::new() };
        job.report()
            .items
            .into_iter()
            .enumerate()
            .map(DesktopItem::from_item)
            .collect()
    }

    pub fn cancel(&self, job_id: u64) {
        let job = self.session.lock().unwrap().jobs.get(&job_id).cloned();
        if let Some(job) = job {
            job.cancel();
        }
    }

    /// Dismissal releases only completed bookkeeping, never published files.
    pub fn forget(&self, job_id: u64) {
        let mut session = self.session.lock().unwrap();
        if let Some(job) = session.jobs.get(&job_id)
            && job.report().items.iter().all(|item| item.outcome.is_some())
        {
            session.jobs.remove(&job_id);
        }
    }

    /// Dropping the engine atomically closes intake, cancels and joins workers.
    /// The caller can still obtain the final outcomes after a commit race.
    pub fn shutdown(&self) {
        self.session.lock().unwrap().engine = Err("shutdown");
    }
}

#[cfg(test)]
mod tests;
