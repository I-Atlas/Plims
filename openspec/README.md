# Plims specifications

OpenSpec is the source of truth for Plims. The [original brief](../Plims-Codex-Plan.md) is historical input. The roadmap supersedes its sequence, scope and release gates. Specifications define expected behavior. The active checklist tracks implementation and verification.

## Reading order

1. Read the [roadmap](roadmap.md) for product decisions, [requirement owners](roadmap.md#requirement-ownership), milestones and exit criteria. The active foundation covers [M0](roadmap.md#m0) and [M1](roadmap.md#m1). The [image implementation sequence](roadmap.md#image-implementation-sequence), [Mac workflows](roadmap.md#m3), [batch processing](roadmap.md#m4), [video processing](roadmap.md#m5), [advanced compression](roadmap.md#m6) and [local automation](roadmap.md#m7) track the available M2–M7 work until formal promotion.
2. Read the relevant [capabilities](#capability-index), then the [foundation proposal](changes/validate-media-foundation/proposal.md), [design](changes/validate-media-foundation/design.md) and [native checklist](changes/validate-media-foundation/design.md#native-test-checklist).
3. Resume the earliest eligible unchecked [task](changes/validate-media-foundation/tasks.md) on Apple Silicon. Preserve task IDs across scope changes. The gaps correspond to [M10](roadmap.md#m10) and [M11](roadmap.md#m11). Windows is a separate, deferred track and does not gate any Mac milestone.

## Capability index

| Capability | Scope | Contract |
| --- | --- | --- |
| [Media jobs](specs/media-jobs/spec.md) | Job identity, item states, limits, cancellation and interface parity | Baseline · J01, J02, R02 |
| [File safety](specs/file-safety/spec.md) | Originals, scoped local inputs, collisions, publication and cleanup | Baseline · F01, F02 |
| [Recipes](specs/recipes/spec.md) | Typed actions, triggers, validation, versioned catalog and frozen settings | Baseline · R01 |
| [Platform builds](changes/validate-media-foundation/specs/platform-builds/spec.md) | Apple Silicon builds and engine tests | Active · B01–B03 |
| [Image optimization](changes/validate-media-foundation/specs/image-optimization/spec.md) | Inspect, orient, fit and verify WebP | Active · I01 |
| [Native dropzone](changes/validate-media-foundation/specs/native-dropzone/spec.md) | Menu bar, held Finder drops and result cards | Active · D01, D02 |
| [Agent entry points](changes/validate-media-foundation/specs/agent-entrypoints/spec.md) | CLI inspection, Web ready, interruption and parity | Active · A01 |

## Fixtures

Keep media outside OpenSpec. Use [specs/fixtures/](../specs/fixtures/README.md) for small synthetic files or deterministic generators. Document each case with its inputs, paths, operation or preset revision, expected properties and allowed file changes. Work on disposable copies in fresh directories. Never use private user media or live client settings.

- Include a transparent PNG with a known alpha pattern and asymmetric colored corners, EXIF-rotated JPEG, portrait and small inputs, a known-good deterministic lossless round trip and distinct contents under duplicate basenames.
- Include Unicode paths, corrupted input, denied writes, controlled cancellation and concurrent jobs. Generate host-specific conditions such as permissions, junctions and write races in the test directory.
- Reuse expectations across Rust, the Swift bridge and CLI, then in MCP and Windows when each is introduced. Decode outputs and compare geometry, media type, alpha and constraints. Compare bytes for unchanged originals and deterministic lossless cases. Keep hardware encoder comparisons property-based.
- Verify a held Finder drag separately from simulated state handling. In M10 use private temporary read and write roots for client tests. In M11 repeat native checks with Explorer.

## Validation and archive

Use the [spec-driven configuration](config.yaml). OpenSpec is a planning tool and is optional for building Plims. Prefer the repository's pinned or installed CLI. Check `openspec --version` and command help before using version-specific options. Run from the Plims root.

```sh
openspec list --specs
openspec list
openspec status --change validate-media-foundation
openspec validate --all --strict
```

1. Expect the three baselines and one active change above during the foundation. Check metadata, proposal, delta specs, design and task readiness. Inspect local links and anchors, duplicate headings, normative statements, scenarios, the ID map and the diff. If the CLI is unavailable, report the gap in chat and leave strict validation pending.
2. Use `tasks.md` for numbered checkboxes and completion criteria. Check off work only after verification. Summarize results and blockers in chat. Keep test output and run history out of OpenSpec.
3. After all of the change's acceptance criteria pass, run `openspec archive validate-media-foundation`. Review the merged specifications and repair active links, including relative links in moved documents. Run inventory and strict validation again.
4. Promote [M2 image processing](roadmap.md#m2) after the Mac foundation passes. Follow the [dependencies](roadmap.md#delivery-order) for subsequent promotions, skipping M11 while Windows is deferred. Check for an existing change before `openspec new change <change-name>`. Update the active milestone, config, links and status command. Keep one active checklist and all later work on the roadmap.
5. Follow the active schema's artifact instructions. Give each behavior one owner. Declare capability paths in the proposal and use `## ADDED Requirements` for new behavior. For `## MODIFIED Requirements` retain the full original heading and all applicable scenarios. Use `### Requirement:` with SHALL or MUST and at least one concrete `#### Scenario:` with WHEN and THEN. Include negative paths. Explain design alternatives and recovery. Number each implementation checkbox and give it a verifiable outcome.

## Working agreements

Inspect applicable instructions and the working tree before editing. Preserve existing work, local file exclusions and the GPLv3 license. Keep project files, tests, documentation and default UI copy in English. Treat references as read-only. Keep changes in the Plims repository and do not push, publish or change machine-wide settings without explicit authorization.

## Resume prompts

### Continue the active change

> Read the Plims OpenSpec guide and active change. Resume the next eligible unchecked task on this host. Implement and verify one coherent workflow, update the checkboxes and summarize the results in chat. Keep later milestones deferred.

### Promote the image workflow

> After the M0–M1 Mac acceptance checks pass, archive the foundation and promote M2. Retain the existing PNG, JPEG and WebP workflows. Continue with the remaining format directions and editing controls. Keep Web ready compatible and retain the independent Windows track.
