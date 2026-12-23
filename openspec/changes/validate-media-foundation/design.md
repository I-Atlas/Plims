# Apple Silicon media foundation design

## Context

The [proposal](proposal.md) covers Web ready in Finder, the macOS chooser and the CLI. The [platform decisions](../../roadmap.md#architecture-and-platforms) keep the engine reusable. The current desktop bridge resolves a built-in selection and a sibling destination. Its single WebP action is a compatibility case for later controls.

## Goals / Non-Goals

Make it possible to trace a single input from a frozen preset to a verified destination or a typed failure on the Mac. Keep work cancellable through UI teardown and CLI interruption. The [later milestones](../../roadmap.md#deferred-checklist) own configurable processing, more platforms and agent sessions.

## Decisions

### Share policy in Rust

Separate native engines would duplicate validation and risk different output rules. Use one workspace and gate platform dependencies so the locked engine tests run without another platform’s SDK. Start with an inspection call and a typed failure before introducing UI work.

| Owner | Responsibility and lifetime |
| --- | --- |
| `crates/plims-core/` | Resolve the [catalog](../../specs/recipes/spec.md), own in-process queues, job IDs, item state, budgets, cancellation, typed errors and publication policy. Retain each item until terminal cleanup. |
| `crates/plims-media/` | Probe, orient, resize, encode and verify through local adapters. Own decoder handles, encoder processes and temporary resources only for their operation. Report capabilities from the actual build. |
| `crates/plims-ffi/` | Generate a narrow UniFFI surface for Swift. Carry IDs, paths, metadata, typed outcomes and throttled progress. Keep media buffers in Rust and full video frames off the bridge. |
| `apps/macos/` | Own menu bar, SwiftUI state, AppKit panel, permission requests, registrations and drag callbacks. Keep presentation on the main actor. |
| `crates/plims-cli/` | Parse typed clap options, wait for the job, map errors to documented exit codes and route Ctrl+C to cancellation. |

A daemon would require shared job identity, authentication and crash recovery across processes before the first workflow needs them. Use process-local jobs and share only versioned catalog data. Publish edits as atomic replacements and read a complete revision before enqueueing. Hold the resolved plan until every item is terminal. Simultaneous writers still compete for filenames at publication.

### Make publication the commit point

A preflight existence check alone leaves a race with other callers. Apply [file safety](../../specs/file-safety/spec.md) with the following ownership protocol.

1. Resolve the caller's authority and recipe. Reject an invalid plan before running a step. Keep item-level probe or processing failures separate so accepted batches can partially succeed.
2. Open inputs under the validated scope and probe content. Bound decoded pixels, workers, queue, memory, temporary bytes, retries and time before allocating expensive resources. Choose maintained codecs after checking their actual format support, build options and redistribution obligations.
3. On a worker, apply EXIF orientation once, derive the proportional fit from display dimensions and encode. Decode the staged WebP for verification. Distinguish an explicit conversion from an optimization-only size comparison.
4. Keep intermediates in Plims-owned storage. Stage the verified candidate privately on the destination volume. Recheck destination authority and use a native atomic no-replace operation. Retry a competing name within limits or return a conflict. Report the actual winning path.
5. Serialize terminal state with publication. Cancellation before commit removes queued work, stops active codecs and reaps helpers. Close handles and unlink only owned partials. If commit succeeds first, retain the file and return success even when a cancel signal is already in transit. Never infer ownership from a filename alone.

### Compare the two entry paths

The chooser selects `web-ready` by ID. The drop binding must resolve to the same built-in revision. The CLI runs that ID with the app closed. The desktop uses a sibling destination and the CLI may choose an existing output directory. Compare media properties and outcome classes, allowing different absolute paths and collision suffixes. A failed item cannot advertise a usable file. Interpret a matching decoded result separately from a byte-identical original.

Keep the two CLI commands usable without a server or GUI. Reserve stdout for one JSON result in JSON mode, send diagnostics to stderr and preserve the [documented exit codes](../../../README.md#web-ready). M10 adds session ownership and [agent permissions](../../roadmap.md#agent-access) before exposing any tool.

### Keep the desktop responsive

A foreground window can take focus during a drag. Use a passive reveal near the pointer, clamp to that display's usable area after coordinate conversion and allow deliberate interaction separately. Keep the chooser reachable on registration failure. Perform probing, conversion and verification off the UI thread. Apply throttled updates by job and item ID, suppress stale callbacks and stop rendering when hidden.

- **Mac** — Host SwiftUI in a floating AppKit NSPanel. Use AppKit drag destinations for file URLs. Retain the drop context until references are handed to the engine. Unsubscribe callbacks before disposing the Swift bridge.
- **Lifetime** — The panel owns its subscriptions. The engine owns work and outputs. Detach hidden or dismissed views safely. Explicit cancellation targets a job. On process shutdown, stop intake, drain or cancel outstanding work and release native registrations and workers.

## Risks / Trade-offs

| Risk | Detection and response |
| --- | --- |
| A build succeeds for the wrong host or mixes slices | Inspect the actual host, Rust target, deployment target and every Mach-O. |
| Rotation is applied twice or transparent pixels flatten | Use asymmetric colored corners and alpha samples. Decode the final image and compare it with the oriented reference. |
| A backend misreports capability or hangs | Probe supported directions, inject missing codecs and timeouts, then verify bounded failure and worker cleanup. |
| A race redirects an output or steals another process's partial | Swap path components before open and commit, race concurrent jobs and restart with live, abandoned and unfamiliar files. Fail closed if ownership or scope is uncertain. |
| A drag works only in a simulated environment | Check focus before and after reveal in Finder. Keep the pinned or chooser path available while reproducing failures. |
| UI or CLI lifetime ends before callbacks | Hide the panel, quit or interrupt the CLI during work. Inspect remaining registrations, handles, children, partials and committed outputs. |

## Native test checklist

Run on Apple Silicon with Finder. Use the same [synthetic fixtures](../../README.md#fixtures), a fresh working copy, an empty output directory and a byte-for-byte reference copy of each original.

1. From a clean checkout run the [locked checks](../../roadmap.md#m0) and `./scripts/check-macos.sh`. Verify the OS build, CPU, toolchain versions, binary architectures, dimensions and typed error. Check the deployment target separately from the OS running the tests.
2. Open the menu bar entry, remap the shortcut and use the chooser. Cause a shortcut conflict and verify the fallback. Check keyboard access and placement at opposite edges on a second display with a different scale.
3. Start dragging three PNGs from Finder. Keep holding, reveal Plims, observe which app has focus, move onto Web ready and release once. Check three results. Repeat with duplicate names from distinct directories and Unicode paths. Abandon one drag before release.
4. Inspect the thumbnail, name, progress, bytes and destination. Compare decoded geometry, alpha and orientation. Reveal and copy the actual colliding output and dismiss the card. Test corrupt data, denied writes, cancellation while queued and running and a second independent job.
5. Quit Plims. Run the [M1 commands](../../roadmap.md#command-examples) on the same fixtures in a fresh directory, then repeat with a corrupt item, unknown preset and simultaneous writers. Interrupt a running conversion and inspect JSON, stderr, status and remaining files.
6. Compare effective revisions, outputs, warnings and typed failures across Finder, chooser and CLI. Use `cmp` for originals and deterministic lossless references. Check for stray workers and files. Measure idle CPU with UI hidden, peak memory, elapsed time and backend. Keep missing hardware or inaccessible interactions pending.

## Migration Plan

Keep the existing menu shortcut, fixture suite, CLI and saved files intact. Reuse the current Web ready preset when M2 introduces typed requests. If a native adapter regresses, restore the previous working entry path and release any replacement registrations. If a catalog write fails, keep the last complete version. On restart recover only demonstrably inactive owned partials. Retain originals and committed results across rollback.

## Handoff to image processing

Keep a single [M0–M1 checklist](tasks.md) until the native and CLI checks pass. Task numbers stay stable. The [M10 access checks](../../roadmap.md#agent-access) and [M11 host checks](../../roadmap.md#m11) retain the deferred parts of the old checklist. Archive only this Mac scope, then promote [M2](../../roadmap.md#m2).
