use std::path::PathBuf;
use std::process::ExitCode;
use std::sync::{Arc, Mutex};

use clap::error::ErrorKind;
use clap::{Parser, Subcommand};
use plims_core::catalog::{Catalog, RecipeError, Selection};
use plims_core::jobs::{Engine, Job, Limits, Origin, Outcome, Report, SubmitError};
use plims_core::output::{Destination, SizeChange};
use serde_json::json;

#[repr(u8)]
enum Status {
    Success = 0,
    Invalid = 2,
    Failed = 3,
    Partial = 4,
    Cancelled = 130,
}

impl std::process::Termination for Status {
    fn report(self) -> ExitCode {
        ExitCode::from(self as u8)
    }
}

#[derive(Parser)]
#[command(
    name = "plims",
    version,
    about = "Inspect and prepare local images with Plims"
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Inspect a local PNG, JPEG or WebP in display orientation.
    Inspect {
        path: PathBuf,
        #[arg(long)]
        json: bool,
    },
    /// Apply a saved preset to one or more images.
    #[command(subcommand)]
    Pipeline(Pipeline),
}

#[derive(Subcommand)]
enum Pipeline {
    /// Wait for all inputs and report each verified output.
    #[command(
        after_help = "Example: plims pipeline run web-ready photo.png --output-dir out --json"
    )]
    Run {
        /// Built-in preset ID (web-ready).
        preset: String,
        #[arg(required = true, num_args = 1..)]
        inputs: Vec<PathBuf>,
        /// Existing output directory. Defaults to each input's directory.
        #[arg(long)]
        output_dir: Option<PathBuf>,
        #[arg(long)]
        json: bool,
    },
}

fn error(json: bool, exit: Status, code: &str, message: impl std::fmt::Display) -> Status {
    if json {
        println!("{}", json!({ "error": code }));
    }
    eprintln!("{code}: {message}");
    exit
}

fn inspect(path: PathBuf, json: bool) -> Status {
    match plims_core::inspect(&path) {
        Ok(info) => {
            if json {
                println!("{}", json!(info));
            } else {
                println!(
                    "{} {}x{} ({} bytes, transparency: {})",
                    info.media_type, info.width, info.height, info.bytes, info.transparent
                );
            }
            Status::Success
        }
        Err(e) => error(json, Status::Failed, e.code(), e),
    }
}

fn run(preset: String, inputs: Vec<PathBuf>, directory: Option<PathBuf>, json: bool) -> Status {
    let Ok(state) = tempfile::tempdir() else {
        return error(
            json,
            Status::Failed,
            "storage_failed",
            "cannot open private storage",
        );
    };
    let Ok(engine) = Engine::new(Limits::default(), state.path().to_owned()) else {
        return error(
            json,
            Status::Failed,
            "worker_failed",
            "cannot start the image workers",
        );
    };
    // Install the handler before submitting. Hold the lock through submission
    // so an interrupt cannot miss a job that has already started.
    let active = Arc::new(Mutex::new(None::<Job>));
    let handler = active.clone();
    let mut slot = active.lock().unwrap();
    if ctrlc::set_handler(move || {
        if let Some(job) = handler.lock().unwrap().as_ref() {
            job.cancel();
        }
    })
    .is_err()
    {
        return error(
            json,
            Status::Failed,
            "signal_failed",
            "cannot listen for Ctrl+C",
        );
    }
    let job = match engine.submit(
        Origin::Cli,
        inputs,
        &Catalog::builtin(),
        Selection::Id(&preset),
        directory.map_or(Destination::Sibling, Destination::Directory),
    ) {
        Ok(job) => job,
        Err(e) => {
            let code = match e {
                SubmitError::Recipe(RecipeError::UnknownPreset) => "unknown_preset",
                SubmitError::Capacity => "capacity",
                _ => "invalid_request",
            };
            return error(json, Status::Invalid, code, e);
        }
    };
    *slot = Some(job.clone());
    drop(slot);
    let report = job.wait();
    active.lock().unwrap().take();
    print_report(report, json)
}

fn print_report(report: Report, json: bool) -> Status {
    let mut failed = 0;
    let mut cancelled = false;
    let mut results = Vec::new();
    for (index, item) in report.items.iter().enumerate() {
        // The index identifies the input without reflecting a private path on failure.
        let mut result = json!({ "index": index, "input": item.info });
        match item
            .outcome
            .as_ref()
            .expect("wait returns only terminal items")
        {
            Outcome::Published { path, info, change } => {
                result["status"] = json!("published");
                result["destination"] = json!(path.to_string_lossy());
                result["output"] = json!(info);
                let message = match change {
                    SizeChange::Saved(n) => format!("saved {n} bytes"),
                    SizeChange::Unchanged => "size unchanged".to_owned(),
                    SizeChange::Increased(n) => {
                        result["warning"] = json!("size_increased");
                        format!("increased by {n} bytes")
                    }
                };
                result["size_change"] = json!(change);
                if !json {
                    println!(
                        "[{index}] {} {}x{} ({} bytes, {message})",
                        path.display(),
                        info.width,
                        info.height,
                        info.bytes
                    );
                }
            }
            Outcome::Failed(e) => {
                failed += 1;
                result["status"] = json!("failed");
                result["error"] = json!(e.code());
                eprintln!("[{index}] {}: {e}", e.code());
            }
            Outcome::Cancelled => {
                cancelled = true;
                result["status"] = json!("cancelled");
                eprintln!("[{index}] cancelled");
            }
            Outcome::SkippedLarger { increase } => {
                result["status"] = json!("skipped");
                result["increase"] = json!(increase);
                if !json {
                    println!("[{index}] skipped a {increase} byte increase");
                }
            }
            Outcome::Inspected => {
                result["status"] = json!("inspected");
                if !json {
                    println!("[{index}] inspected");
                }
            }
        }
        results.push(result);
    }
    if json {
        println!(
            "{}",
            json!({
                "job_id": report.id,
                "catalog_revision": report.plan.catalog_revision,
                "preset": report.plan.preset,
                "revision": report.plan.revision,
                "steps": report.plan.steps,
                "items": results,
            })
        );
    }
    if cancelled {
        Status::Cancelled
    } else if failed == 0 {
        Status::Success
    } else if failed == report.items.len() {
        Status::Failed
    } else {
        Status::Partial
    }
}

fn main() -> Status {
    match Cli::try_parse().map(|cli| cli.command) {
        Ok(Command::Inspect { path, json }) => inspect(path, json),
        Ok(Command::Pipeline(Pipeline::Run {
            preset,
            inputs,
            output_dir,
            json,
        })) => run(preset, inputs, output_dir, json),
        Err(e) if matches!(e.kind(), ErrorKind::DisplayHelp | ErrorKind::DisplayVersion) => {
            print!("{e}");
            Status::Success
        }
        // Parser diagnostics may contain a private path.
        Err(_) => error(
            std::env::args_os().any(|arg| arg == "--json"),
            Status::Invalid,
            "invalid_request",
            "try plims --help",
        ),
    }
}
