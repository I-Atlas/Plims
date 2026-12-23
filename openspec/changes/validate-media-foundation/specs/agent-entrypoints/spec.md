# Agent entry points

## Purpose

Let a terminal user inspect and export a local image with the Mac app closed. The [M10 plan](../../../../roadmap.md#m10) owns the later MCP transport and permissions.

## ADDED Requirements

### Requirement: A01 Headless CLI

With no GUI running, `plims inspect` and `plims pipeline run web-ready` SHALL execute the [image contract](../image-optimization/spec.md). The CLI SHALL wait by default, emit only machine-readable results on stdout in JSON mode, send diagnostics to stderr and document distinct stable exit codes for success, invalid request, processing failure, partial batch failure and cancellation.

#### Scenario: Inspect and export from a terminal

- **WHEN** a caller uses the [first two CLI examples](../../../../roadmap.md#command-examples) with the app closed
- **THEN** each command returns parseable JSON and success after completion
- **AND** the reported destination is a verified WebP in the selected directory

#### Scenario: Distinguish invalid requests from processing failures

- **WHEN** a caller submits an unknown preset, a corrupt image and a mixed valid and corrupt batch in separate requests
- **THEN** the CLI distinguishes invalid request, processing failure and partial batch failure in exit status and typed results without mixing diagnostics into JSON

#### Scenario: Interrupt the CLI

- **WHEN** the caller presses Ctrl+C during an active conversion
- **THEN** the CLI requests [job cancellation and cleanup](../../../../specs/media-jobs/spec.md#requirement-j02-cancellation-and-teardown) and reports the final outcome with the appropriate exit code

### Requirement: A01 Headless workflow parity

The two commands SHALL use the same inspection, preset, safety and [outcome semantics](../../../../specs/media-jobs/spec.md#requirement-r02-equivalent-operations-across-interfaces) as the Mac app. The CLI MUST work without starting a GUI or background service.

#### Scenario: Compare a Finder drop with a CLI conversion

- **WHEN** a caller runs the same Web ready revision on the same rotated JPEG and transparent PNG in Finder and then in the CLI with the app closed
- **THEN** the two routes agree on displayed orientation, decoded geometry, alpha and size policy and report their own actual output paths
- **AND** neither route changes the originals or replaces existing files

#### Scenario: A batch includes invalid data

- **WHEN** a terminal caller submits a valid image and a corrupt image together
- **THEN** each result retains its input index, the valid export remains usable and the CLI returns the partial failure code
