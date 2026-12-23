//! Bounded in-process queue. Inputs keep their original index through retries.
use std::collections::VecDeque;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, Weak};
use std::thread::{self, JoinHandle};
use std::time::Instant;

use plims_media::decode;
use thiserror::Error;

use crate::catalog::{Catalog, Operation, Plan, RecipeError, Selection};
use crate::images::{ExportOperation, Geometry, by_type};
use crate::output::{Candidate, Destination, OutputError, SizeChange, Stage};
use crate::{DecodeLimits, ImageInfo, MediaError};

static NEXT_JOB: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Origin {
    Drop,
    Shortcut,
    Automatic,
    Cli,
    Mcp,
}

#[derive(Clone, Copy, Debug)]
pub struct Limits {
    pub workers: usize,
    pub queued: usize,
    pub decode: DecodeLimits,
    pub temporary_bytes: u64,
    pub retries: u8,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            workers: 2,
            queued: 64,
            decode: DecodeLimits::default(),
            temporary_bytes: 64 * 1024 * 1024,
            retries: 1,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Phase {
    Queued,
    Inspecting,
    Processing,
    Verifying,
    Committing,
    Finished,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum Outcome {
    Inspected,
    Published {
        path: PathBuf,
        info: ImageInfo,
        change: SizeChange,
    },
    SkippedLarger {
        increase: u64,
    },
    Failed(OutputError),
    Cancelled,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Progress {
    Indeterminate,
    Rows { completed: u32, total: u32 },
}

#[derive(Clone, Debug)]
pub struct Item {
    pub source: PathBuf,
    pub phase: Phase,
    pub progress: Progress,
    pub attempts: u16,
    pub info: Option<ImageInfo>,
    pub outcome: Option<Outcome>,
}

#[derive(Clone, Debug)]
pub struct Report {
    pub id: u64,
    pub origin: Origin,
    pub plan: Plan,
    pub destination: Destination,
    pub limits: Limits,
    pub items: Vec<Item>,
}

impl Report {
    /// Count completed items separately from progress within a codec phase.
    pub fn progress(&self) -> (usize, usize) {
        (
            self.items
                .iter()
                .filter(|item| item.outcome.is_some())
                .count(),
            self.items.len(),
        )
    }

    fn finish(&mut self, index: usize, outcome: Outcome) {
        let item = &mut self.items[index];
        if item.outcome.is_none() {
            item.phase = Phase::Finished;
            item.progress = Progress::Indeterminate;
            item.outcome = Some(outcome);
        }
    }
}

#[derive(Debug, Error, Eq, PartialEq)]
pub enum SubmitError {
    #[error("select one or more files")]
    Empty,
    #[error("worker and queue capacity exceeded")]
    Capacity,
    #[error("invalid worker, timeout or queue setting")]
    Limits,
    #[error("cannot start an engine worker")]
    Worker,
    #[error(transparent)]
    Recipe(#[from] RecipeError),
}

struct State {
    report: Mutex<Report>,
    cancelled: AtomicBool,
    changed: Condvar,
    queue: Weak<Queue>,
}

#[derive(Clone)]
pub struct Job(Arc<State>);

impl Job {
    pub fn report(&self) -> Report {
        self.0.report.lock().unwrap().clone()
    }

    pub fn wait(&self) -> Report {
        let report = self.0.report.lock().unwrap();
        let report = self
            .0
            .changed
            .wait_while(report, |report| {
                report.items.iter().any(|item| item.outcome.is_none())
            })
            .unwrap();
        report.clone()
    }

    pub fn cancel(&self) {
        if let Some(queue) = self.0.queue.upgrade() {
            self.cancel_locked(&mut queue.work.lock().unwrap());
        }
    }

    fn cancel_locked(&self, work: &mut Work) {
        // Acquire the queue lock before any report lock. Commit never takes both.
        let mut report = self.0.report.lock().unwrap();
        self.0.cancelled.store(true, Ordering::Release);
        work.pending.retain(|(job, index)| {
            if Arc::ptr_eq(&self.0, &job.0) {
                report.finish(*index, Outcome::Cancelled);
                false
            } else {
                true
            }
        });
        self.0.changed.notify_all();
    }

    fn phase(&self, index: usize, phase: Phase) {
        {
            let mut report = self.0.report.lock().unwrap();
            let item = &mut report.items[index];
            item.phase = phase;
            item.progress = Progress::Indeterminate;
            if phase == Phase::Inspecting {
                item.info = None;
            }
        }
        #[cfg(test)]
        if let Some(queue) = self.0.queue.upgrade() {
            (queue.observe)(index, phase);
        }
    }

    fn run(&self, index: usize, queue: &Queue) -> Outcome {
        let mut retries = queue.limits.retries;
        loop {
            self.0.report.lock().unwrap().items[index].attempts += 1;
            match self.attempt(index, queue) {
                Err(OutputError::Media(MediaError::Timeout)) if retries > 0 => retries -= 1,
                Err(error) => return Outcome::Failed(error),
                Ok(outcome) => return outcome,
            }
        }
    }

    fn attempt(&self, index: usize, queue: &Queue) -> Result<Outcome, OutputError> {
        let limits = queue.limits;
        let start = Instant::now();
        let check = || {
            if self.0.cancelled.load(Ordering::Acquire) {
                Err(MediaError::Cancelled)
            } else if start.elapsed() >= limits.decode.timeout {
                Err(MediaError::Timeout)
            } else {
                Ok(())
            }
        };
        let (source, operation, destination) = {
            let report = self.0.report.lock().unwrap();
            (
                report.items[index].source.clone(),
                report.plan.operation,
                report.destination.clone(),
            )
        };
        self.phase(index, Phase::Inspecting);
        let image = decode(&source, limits.decode, check)?;
        let source_info = image.info;
        let format = by_type(source_info.media_type)
            .filter(|c| c.read)
            .ok_or(MediaError::Unsupported)?
            .format;
        {
            let mut report = self.0.report.lock().unwrap();
            report.items[index].info = Some(source_info);
            if !report.plan.inputs.contains(&format) {
                return Err(MediaError::Unsupported.into());
            }
        }
        check()?;
        if operation == Operation::Inspect {
            return Ok(Outcome::Inspected);
        }

        self.phase(index, Phase::Processing);
        check()?;
        let mut total = source_info.height;
        let candidate = match operation {
            Operation::Export(options) => {
                let (width, height) = options.geometry.bounds(source_info);
                let image = match options.geometry {
                    Geometry::Crop { width, height } => image.center_crop(width, height, check)?,
                    _ => image,
                };
                let export = image.into_export(
                    options.encoding(format),
                    width,
                    height,
                    limits.decode,
                    check,
                )?;
                total = export.height();
                Candidate::Export(export)
            }
            Operation::Webp {
                max_width,
                max_height,
            } => Candidate::Webp(image.into_webp(max_width, max_height, limits.decode, check)?),
            Operation::OptimizePng | Operation::ConvertPng => Candidate::Png(image),
            Operation::Inspect => unreachable!(),
        };
        check()?;
        let mut stage = Stage::create(&source, &destination, &queue.state_dir)?;
        // Bound updates to at most 100 per encode, independent of image size.
        let stride = total.div_ceil(100);
        let bytes = stage.write(&candidate, limits.temporary_bytes, check, |completed| {
            if completed.is_multiple_of(stride) || completed == total {
                self.0.report.lock().unwrap().items[index].progress =
                    Progress::Rows { completed, total };
            }
        })?;
        self.phase(index, Phase::Verifying);
        let info = stage.verify(&candidate, limits.decode, bytes, check)?;
        check()?;
        let change = SizeChange::measure(source_info.bytes, info.bytes);
        let optimize = matches!(operation, Operation::OptimizePng)
            || matches!(operation, Operation::Export(o) if o.operation == ExportOperation::Optimize);
        if optimize && let SizeChange::Increased(increase) = change {
            return Ok(Outcome::SkippedLarger { increase });
        }

        self.phase(index, Phase::Committing);
        // Serialize the final cancellation check and the filesystem claim.
        // A published outcome is irrevocable, even before worker bookkeeping ends.
        let _publication = self.0.report.lock().unwrap();
        check()?;
        let path = stage.commit()?;
        Ok(Outcome::Published { path, info, change })
    }
}

#[derive(Default)]
struct Work {
    pending: VecDeque<(Job, usize)>,
    running: Vec<(Job, usize)>,
    closing: bool,
}

struct Queue {
    limits: Limits,
    state_dir: PathBuf,
    work: Mutex<Work>,
    ready: Condvar,
    #[cfg(test)]
    observe: Box<dyn Fn(usize, Phase) + Send + Sync>,
}

impl Queue {
    fn worker(&self) {
        loop {
            let (job, index) = {
                let work = self.work.lock().unwrap();
                let mut work = self
                    .ready
                    .wait_while(work, |w| w.pending.is_empty() && !w.closing)
                    .unwrap();
                let Some(item) = work.pending.pop_front() else {
                    break;
                };
                work.running.push(item.clone());
                item
            };
            let result = job.run(index, self);
            let mut work = self.work.lock().unwrap();
            work.running
                .retain(|(other, i)| *i != index || !Arc::ptr_eq(&other.0, &job.0));
            let mut report = job.0.report.lock().unwrap();
            let cancelled = job.0.cancelled.load(Ordering::Acquire);
            let outcome = if cancelled && !matches!(result, Outcome::Published { .. }) {
                Outcome::Cancelled
            } else {
                result
            };
            report.finish(index, outcome);
            job.0.changed.notify_all();
        }
    }
}

pub struct Engine {
    queue: Arc<Queue>,
    workers: Vec<JoinHandle<()>>,
}

impl Engine {
    /// Use an existing, private directory for staging ownership records.
    pub fn new(limits: Limits, state_dir: PathBuf) -> Result<Self, SubmitError> {
        Self::start(Queue {
            limits,
            state_dir,
            work: Mutex::default(),
            ready: Condvar::new(),
            #[cfg(test)]
            observe: Box::new(|_, _| {}),
        })
    }

    fn start(queue: Queue) -> Result<Self, SubmitError> {
        let limits = queue.limits;
        if !(1..=16).contains(&limits.workers)
            || limits.queued > 4096
            || limits.decode.timeout.is_zero()
        {
            return Err(SubmitError::Limits);
        }
        let mut engine = Self {
            queue: Arc::new(queue),
            workers: Vec::new(),
        };
        for _ in 0..limits.workers {
            let queue = engine.queue.clone();
            let worker = thread::Builder::new()
                .name("plims-worker".into())
                .spawn(move || queue.worker())
                .map_err(|_| SubmitError::Worker)?;
            engine.workers.push(worker);
        }
        Ok(engine)
    }

    pub fn submit(
        &self,
        origin: Origin,
        inputs: Vec<PathBuf>,
        catalog: &Catalog,
        selection: Selection<'_>,
        destination: Destination,
    ) -> Result<Job, SubmitError> {
        if inputs.is_empty() {
            return Err(SubmitError::Empty);
        }
        let plan = catalog.resolve(selection)?;
        let limits = self.queue.limits;
        let mut work = self.queue.work.lock().unwrap();
        let available = limits.queued + limits.workers - work.running.len() - work.pending.len();
        if inputs.len() > available {
            return Err(SubmitError::Capacity);
        }
        let count = inputs.len();
        let report = Report {
            id: NEXT_JOB.fetch_add(1, Ordering::Relaxed),
            origin,
            plan,
            destination,
            limits,
            items: inputs
                .into_iter()
                .map(|source| Item {
                    source,
                    phase: Phase::Queued,
                    progress: Progress::Indeterminate,
                    attempts: 0,
                    info: None,
                    outcome: None,
                })
                .collect(),
        };
        let job = Job(Arc::new(State {
            report: Mutex::new(report),
            changed: Condvar::new(),
            cancelled: AtomicBool::new(false),
            queue: Arc::downgrade(&self.queue),
        }));
        work.pending
            .extend((0..count).map(|index| (job.clone(), index)));
        self.queue.ready.notify_all();
        Ok(job)
    }
}

impl Drop for Engine {
    fn drop(&mut self) {
        {
            let mut work = self.queue.work.lock().unwrap();
            work.closing = true;
            let active: Vec<_> = work.running.iter().map(|(job, _)| job.clone()).collect();
            for job in active {
                job.cancel_locked(&mut work);
            }
            while let Some((job, _)) = work.pending.front().cloned() {
                job.cancel_locked(&mut work);
            }
            self.queue.ready.notify_all();
        }
        for worker in self.workers.drain(..) {
            let _ = worker.join();
        }
    }
}

#[cfg(test)]
mod tests;
