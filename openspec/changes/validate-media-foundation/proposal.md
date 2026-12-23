# Validate the media foundation on Apple Silicon

## Why

A developer needs to turn a handful of local PNGs or JPEGs into predictable web assets. [M0](../../roadmap.md#m0) proves the shared engine and Swift boundary. [M1](../../roadmap.md#m1) follows a real Finder drag through the saved result and compares it with a terminal run. This gives [M2](../../roadmap.md#m2) a reliable starting point for more image formats and controls.

## What Changes

- Scope the foundation to macOS 14+ on Apple Silicon, the shared Rust work and two existing CLI commands. Keep the locked workspace portable.
- Verify that Web ready preserves orientation, transparency and originals and reports the actual output even after a naming collision.
- Check passive reveal during a held Finder drag, the chooser fallback, result actions, interruptions and independent concurrent jobs.
- Move the MCP session, tool contracts and client checks to [M10](../../roadmap.md#m10). Reserve the Windows host, native checks and cross-platform comparison for the independent [M11](../../roadmap.md#m11) track. Neither is required to close this change.

## Capabilities

### New Capabilities

- `platform-builds` — [B01–B03](specs/platform-builds/spec.md) cover reproducible Apple Silicon builds and engine conformance.
- `image-optimization` — [I01](specs/image-optimization/spec.md) covers inspection, orientation, proportional fitting and verified WebP export.
- `native-dropzone` — [D01–D02](specs/native-dropzone/spec.md) cover the menu bar, held Finder drag, fallback and usable result cards.
- `agent-entrypoints` — [A01](specs/agent-entrypoints/spec.md) covers the initial headless CLI and parity with the Mac workflow.

### Modified Capabilities

None. [Media jobs](../../specs/media-jobs/spec.md), [file safety](../../specs/file-safety/spec.md) and [recipes](../../specs/recipes/spec.md) apply as each interface becomes available.

## Impact

Keep the existing Rust crates, Swift/UniFFI bridge, CLI syntax, preset ID, output naming and user preferences. The [design](design.md) defines ownership and recovery. The [checklist](tasks.md) preserves completed work and leaves live observations open. No new daemon, permission, client configuration, data migration or network access is required.

[M2](../../roadmap.md#m2) owns additional image formats and controls. The [deferred checklist](../../roadmap.md#deferred-checklist) covers desktop refinements, batching, automation, integrations and release work. This change makes no claims about those features or Windows readiness.
