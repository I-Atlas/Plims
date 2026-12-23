# Platform builds

## Purpose

Prove that the Apple Silicon host and CLI can reproduce the same engine results in a clean checkout.

## ADDED Requirements

### Requirement: B01 Reproducible engine and host checks

A clean checkout SHALL supply pinned toolchain instructions, a locked Rust workspace with tests, a minimal CLI and a reproducible [native check script](../../../../../scripts/check-macos.sh) with exact commands. The Swift host MUST exercise real engine calls through generated UniFFI bindings.

#### Scenario: Clean native checkout

- **WHEN** a developer follows the [M0 commands](../../../../roadmap.md#m0) and runs the documented host script on Apple Silicon
- **THEN** formatting, lint, locked tests and host checks pass without changing the lockfile or requiring another platform's SDK
- **AND** the CLI and Swift host report measured dimensions for a valid image and a typed failure for a corrupt one

#### Scenario: Dependency resolution drifts

- **WHEN** a dependency change would require a lockfile refresh
- **THEN** the locked check fails without silently resolving a new dependency set

### Requirement: B02 Native architecture gates

Mac Debug and Release builds SHALL enforce `ARCHS = arm64`, macOS 14 as the deployment baseline and Rust target `aarch64-apple-darwin` on Apple Silicon. Checks MUST verify host architecture and exactly one arm64 slice in every shipped Mach-O, including the app, CLI, dylibs and helper tools.

#### Scenario: Verify the Mac build inventory

- **WHEN** both configurations are checked with `uname -m`, build settings, Rust target inspection and `lipo -archs` on every binary
- **THEN** the host and all Mach-O results read exactly `arm64` and the deployment and Rust targets match

#### Scenario: Reject an incompatible helper

- **WHEN** an otherwise arm64 build contains one Intel-only or Universal helper
- **THEN** the build gate fails and identifies that binary without falling back to Rosetta

### Requirement: B03 Shared image conformance suite

The initial image engine SHALL pass unit checks for [J01, J02 and R02](../../../../specs/media-jobs/spec.md), [F01 and F02](../../../../specs/file-safety/spec.md) and [R01](../../../../specs/recipes/spec.md) in M0. The M1 interfaces SHALL exercise these contracts with the same [synthetic cases](../../../../README.md#fixtures).

#### Scenario: Compare a deterministic sample

- **WHEN** the engine and Mac host suites inspect the transparent colored-corner fixture and run a known-good lossless round trip
- **THEN** dimensions, corner positions, alpha samples and the deterministic lossless reference match the recorded expectations

#### Scenario: Exercise adverse conditions

- **WHEN** suites process duplicate basenames, Unicode paths, corrupted data, denied writes, cancellations and simultaneous jobs
- **THEN** the results match the fixture outcomes for each input, including untouched originals and the expected committed files
