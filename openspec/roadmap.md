# Plims product roadmap

Plims is a free, [GPLv3](../LICENSE) desktop app for local image and video compression, conversion and automation. A quick drop, a folder of media and a headless request should all use the same named operation. Every workflow, including Batch and MCP, is free. There are no accounts, subscriptions, telemetry, cloud processing or paid file-count limits.

## Delivery order

[The foundation](changes/validate-media-foundation/proposal.md) is the only active change. Its [checklist](changes/validate-media-foundation/tasks.md) covers M0–M1 on Apple Silicon. The first [M2 exports](#image-implementation-sequence), [M3 Mac workflows](#m3), [M4 batch processing](#m4), [M5 video exports](#m5), [M6 compression controls](#m6) and [M7 local automation](#m7) can be exercised alongside Web ready. Formal promotion still follows the M1 native checks and the prerequisites below. Promote one at a time using the [OpenSpec guide](README.md#validation-and-archive). Readiness follows the prerequisites column.

| Stage | User outcome | Prerequisite | Change |
| --- | --- | --- | --- |
| [M0](#m0) | Reproducible Rust engine and Mac host | None | `validate-media-foundation` |
| [M1](#m1) | Web ready from Finder, chooser and terminal | M0 on Mac | Same foundation |
| [M2](#m2) | Choose image format, dimensions and quality | M1 | `expand-image-processing` |
| [M3](#m3) | Use the drop zone, results and settings without interrupting work | M2 | `redesign-mac-workflows` |
| [M4](#m4) | Process large selections and folders in one window | M3 | `process-media-batches` |
| [M5](#m5) | Optimize recordings and mixed image/video batches | M4 | `process-video-files` |
| [M6](#m6) | Compare quality and fit a file under a byte limit | M5 | `control-compression-and-size` |
| [M7](#m7) | Optimize clipboard images and selected folders | M6 | `watch-local-inputs` |
| [M8](#m8) | Build, save and drop onto reusable pipelines | M7 | `edit-and-run-presets` |
| [M9](#m9) | Bind actions to rules, shortcuts and system commands | M8 | `automate-media-workflows` |
| [M10](#m10) | Run the same workflows from CLI and MCP with the GUI closed | M9 | `complete-agent-interfaces` |
| [M11](#m11) | Windows 11 x64 client, deferred until Windows work resumes | Shared engine and M10 contracts | `build-windows-client` |
| [M12](#m12) | Install, verify and update a native build | Mac requires M10. Windows also requires M11 | `package-plims`, then `deliver-verified-updates` |
| [M13](#m13) | Export variants and add optional advanced workflows | Relevant installed build and feature dependencies | Independent follow-ups |

**Windows is deferred.** Continue from M10 directly to M12 for macOS. No Windows host, parity test, installer, signing profile or runner gates Apple Silicon development, packaging or updates. Retain the existing Windows probe and portable Rust boundary. Require native checks before shipping each Windows target.

## Product contract

A developer drops three photos, chooses a compatible format, compares the result with the original and drags the chosen file into another app. A designer drops a directory and applies separate image and video settings in a single batch. A developer can later run that same preset against approved project assets from a terminal or agent.

Use [Clop](https://lowtechguys.com/clop/) as a workflow reference. Plims owns its code, interaction design, wording, visuals, app identifiers, release artifacts and update feeds. The product handles images and video only. Audio tracks belong to video processing. Standalone audio is a possible future expansion with no scheduled work.

### Architecture and platforms

| Area | Decision |
| --- | --- |
| Mac | macOS 14+ on Apple Silicon only. Swift 6, SwiftUI, AppKit, menu bar and floating NSPanel. Rust target `aarch64-apple-darwin`. Exclude Intel, Universal packages, Rosetta fallback and Intel CI. |
| Engine | One locked Rust workspace. Rust owns typed requests, preset resolution, resource budgets, job state, paths and error semantics. The native adapters own windows, permissions, shortcuts and system events. |
| Bridge | Swift uses UniFFI for IDs, paths, metadata, capability lists and throttled progress. Use bounded previews. Keep media buffers and full video frames off the bridge. Keep Swift presentation on the main actor and expensive work on workers. |
| Media | Probe, transform, encode and independently validate output properties. Evaluate maintained image codecs and FFmpeg/ffprobe with local input only. Check actual build options, supported directions, licensing, redistribution and helper architectures before bundling. |
| Processes | Start with in-process queues. The CLI waits by default. Each MCP session owns its jobs. Share versioned catalogs via atomic updates. Defer a daemon and cross-process history until justified by a workflow. |
| Windows | M11 links Rust directly with egui/eframe, windows-rs and a native tray. Windows ARM64 is a separate follow-up. |

### Defaults and limits

- Preserve original paths and bytes. Use unique sibling files or a chosen destination. Skip a larger optimization and disclose growth on explicit conversion. Reprocess the original on every change. Ask before flattening alpha, reducing resolution to meet a size target or converting HDR to SDR.
- Treat detected capabilities as the source for every picker and tool. Explain unavailable actions. Never silently substitute a format or discard frames, profiles or streams.
- Keep clipboard monitoring off until enabled. Watch only chosen folders. Never send media or file paths in update requests. Reject executable imports, raw encoder flags and remote media references.
- Keep resource limits independent from UI thresholds. The [current engine budgets](../README.md#engine-limits-and-file-handling) describe a development build. Test representative large photos, recordings and slow volumes before choosing revised limits. Account for memory, disk, parallelism and time per operation.

## Requirement ownership

Baseline and active contracts have one owner each. Deferred IDs live under their milestone until promoted to delta specs. Each milestone's exit check applies only to capabilities introduced by that point.

| ID | Owner | Acceptance check |
| --- | --- | --- |
| J01, J02 | [Media jobs](specs/media-jobs/spec.md) | Report one ordered outcome per input. Bound workers, cancel one job and preserve committed outputs. |
| F01, F02 | [File safety](specs/file-safety/spec.md) | Race writers, reject unsafe inputs and compare originals and competitors bytewise. |
| R01 | [Recipes](specs/recipes/spec.md) | Reject invalid steps and keep the submitted revision stable mid-run. |
| R02 | [Interface parity](specs/media-jobs/spec.md#requirement-r02-equivalent-operations-across-interfaces) | Compare effective operations, properties, constraints and failures across available routes. |
| B01–B03 | [Mac builds](changes/validate-media-foundation/specs/platform-builds/spec.md) | Verify a clean build, arm64 inventory and synthetic conformance suite. |
| I01 | [Web ready](changes/validate-media-foundation/specs/image-optimization/spec.md) | Decode the oriented landscape as a transparent 1920 × 960 WebP. |
| D01, D02 | [Mac dropzone](changes/validate-media-foundation/specs/native-dropzone/spec.md) | Land one held Finder drag, inspect results and act on the actual saved file. |
| A01 | [Initial CLI](changes/validate-media-foundation/specs/agent-entrypoints/spec.md) | Inspect and export headlessly, including partial failure and interruption. |
| I02–I04 | [M2](#m2) | Verify format directions, quality, geometry, animation and private metadata. |
| D03–D05, F03 | [M3](#m3) | Exercise drop, result actions, preferences, naming and conflicts. |
| Q01–Q03 | [M4](#m4) | Process beyond queue capacity with stable progress and per-file retries. |
| V01–V03 | [M5](#m5) | Verify timing, streams, fallback and mixed batches. |
| S01–S03 | [M6](#m6) | Fit or reject a size target, compare samples and test adaptive choices. |
| T02, T03 | [M7](#m7) | Prevent repeated output processing and stale clipboard writes. |
| R03–R05 | [M8](#m8) | Round-trip the editor and exercise compatible preset zones. |
| T01, T04, T05 | [M9](#m9) | Resolve conflicts and invoke the same preset by shortcut or rule. |
| A02, A03 | [M10](#m10) | Verify protocol, parity, session isolation and bounded shutdown. |
| W01–W03 | [M11](#m11) | Require real Explorer, Windows CLI and client results before Windows release. |
| L01–L03, U01 | [M12](#m12) | Install, upgrade and recover on the release target. |
| X01–X03, B04 | [M13](#m13) | Verify each optional export, recovery or platform decision independently. |

## Active milestones

### M0

**Reproducible builds and the shared engine.** Follow [workspace and host tasks](changes/validate-media-foundation/tasks.md#1-m0-workspace) and the [toolchain instructions](../README.md#apple-silicon). Run from a clean Apple Silicon checkout.

```sh
cargo build --workspace --locked
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --locked
./scripts/check-macos.sh
```

**Exit** — Check the unchanged lockfile, both Mac configurations, deployment target and every Mach-O slice. Verify the CLI and Swift host return measured image dimensions and typed failures. Exercise queue and decode limits, cancellation, recovery, catalog validation and concurrent claims.

### M1

**Desktop foundation.** Run the [native checklist](changes/validate-media-foundation/design.md#native-test-checklist) with the [shared fixtures](README.md#fixtures). Keep `web-ready` stable. Fit PNG or JPEG inside 1920 × 1920 without upscaling, apply EXIF orientation once and encode the resulting RGBA samples as lossless WebP.

#### Command examples

Run these examples from the root with a built CLI on PATH. Use a disposable fixture copy under `input/` and an existing empty `out/` directory.

```sh
plims inspect ./input/rotated.jpg --json
plims pipeline run web-ready ./input/landscape.png ./input/rotated.jpg --output-dir ./out --json
```

**Exit** — Accept the same held Finder drag without stealing focus. Verify keyboard and chooser fallback, second-display placement, cancellation, copy, reveal and dismissal. Compare Finder, chooser and closed-app CLI outputs for geometry, alpha, errors, destination ownership and original bytes. A simulation cannot establish live Finder behavior.

### M2

**Image processing.** Let the user choose a useful export before building the full settings window. Extend the existing catalog, media adapters and Swift bridge. Retain the current Web ready preset, revision semantics and CLI behavior.

#### Image format matrix

These are targets for the Mac build. Verify reading and writing separately, including OS-specific directions. P0 is the first usable path. P1 completes core image coverage. P2 belongs to [M13](#m13).

| Priority | Format | Read | Export | Verification |
| --- | --- | --- | --- | --- |
| P0 | JPEG / JPG | Yes | Yes | Orientation, lossy quality, explicit matte for alpha |
| P0 | PNG | Yes | Yes | Lossless samples and transparency |
| P0 | WebP | Yes | Yes | Lossy and lossless modes, alpha |
| P0 | HEIC / HEIF | Yes | Yes | Enumerate supported variants, profile and HDR handling |
| P0 | AVIF | Yes | Yes | Quality, alpha, bit depth and decoder compatibility |
| P1 | GIF | Yes | Yes | Animation timing, loop, disposal and transparency |
| P1 | TIFF | Yes | Yes | Color and bit depth, detect multi-page input |
| P1 | BMP | Yes | Yes | Decode and verify geometry and color |
| P1 | JPEG XL | Yes | Yes | Lossless and lossy options where supported |
| P2 | ICO | Yes | Yes | Multiple icon sizes |
| P2 | SVG | Local rasterization | Raster output only | No scripts, external resources or network fetches |
| P2 | RAW | Selected variants | Developed image only | Report supported camera variants and output profile |

#### Image implementation sequence

- [x] **I02.1** Drive the Mac picker and validation from the linked PNG, JPEG and WebP adapters’ read, write, animation, alpha, color and quality capabilities. Detect content regardless of extension. Check missing decoder and missing encoder independently. [Document unavailable directions](../README.md#codec-selection) and leave unmet targets open.
- [ ] **I02.1** Extend discovery to the remaining matrix entries. Probe platform-specific readers and writers independently and explain unavailable directions in the Mac app.
- [x] **I02.2** Pass a typed request through UniFFI with operation, target format, per-codec options, geometry, metadata policy and destination. Keep the existing preset as a selectable shortcut. Verify the chooser and drop use the same validation, labels, output extension and typed errors.
- [x] **I02.3** Deliver [JPEG, PNG and WebP](../README.md#image-settings) end to end. Provide Optimize, Convert and Resize in the Mac panel. Offer Lossless, Balanced, Strong and Custom where supported. Require explicit permission to flatten transparency for JPEG.
- [ ] **I02.3** Deliver HEIC/HEIF and AVIF. Separate quality from lossless encoding effort. Explain why a choice is unavailable and expose format-specific controls.
- [x] **I03** Support proportional resize by percent, pixel bounds, width, height or long edge. Apply orientation once, avoid accidental enlargement and verify preserved alpha and supported RGB profiles in the [image fixtures](../specs/fixtures/README.md#selectable-image-exports).
- [x] **I03** Center-crop a still image to exact dimensions in oriented source pixels. Reject out-of-bounds crops without publishing a file.
- [ ] **I03** Add aspect ratio, rotation and flip. Preserve color and alpha across the full matrix and require a background for opaque export. Offer metadata retention, stripping EXIF and removing GPS by default on new exports. Make HDR-to-SDR explicit.
- [ ] **I04** Add the P1 adapters and GIF optimization. Allow an explicit frame rate or frame dropping with either preserved duration or faster playback. Reject conversions that would silently discard frames or pages. Include a text or image watermark with position, size, rotation and opacity. Extend it to video in M5.
- [ ] **I02.4** Decode each candidate before publishing. Exercise corrupt, mismatched, large and rotated inputs, transparent samples, profile handling, location tags, incompatible options, cancellation and write failure. Compare lossless samples exactly and lossy output using documented property and quality tolerances. Preserve the M1 cases.

#### Mac acceptance examples

| Input and action | Observable result |
| --- | --- |
| Export a rotated 1500 × 3000 JPEG to WebP at quality 80 with original dimensions | One 3000 × 1500 display image with no second rotation. The original and the Web ready preset stay unchanged. |
| Select JPEG for a transparent PNG | An explicit background choice is required. Cancelling leaves no new file. |
| Set a 1200 px long edge for a 3000 × 1500 source | The decoded result measures 1200 × 600. A smaller source stays at its original size. |
| Read a HEIC on a host with a decoder but no encoder | HEIC can be opened and exported to a working format. The app explains why HEIC output is unavailable. |
| Open a large phone photo beyond the current 24 MP limit | Test the revised memory budget with a 48 MP fixture. Decode within bounds or identify the exhausted resource before excessive allocation. |
| Start a conversion and change the selected quality | The current request retains its original settings. The next request uses the new quality and starts from the original. |

**Exit** — Complete the Mac examples and test each P0 and P1 direction against the matrix. Record an explicit reason for any unavailable backend. A disabled control alone cannot count as a working conversion.

## Deferred checklist

### M3

**Desktop experience.** Keep Plims in the menu bar at rest. Route each local drop to the smallest useful interface. Introduce controls alongside working operations. Folders and large selections route to the [batch window](#m4).

- [x] **D03** Implement the passive target, automatic and manual reveal, pinning, a remappable modifier-only mode, source app exclusions, a pending action preview and one-time strong compression. Exercise the reveal rules, keyboard navigation and per-display placement with the [Mac checks](../scripts/check-macos.sh).
- [ ] **D03** Verify the same held Finder drag lands without focus loss. Test deliberate focus, release and Escape, exclusions, reduced motion and a second display with a different scale. Include light and dark appearances and a conflicting shortcut in the native run.
- [x] **D04** Provide native settings with sidebar navigation, search, live appearance previews, persisted preferences and reset. Apply [image defaults and performance budgets](../README.md#macos-app). Keep manual actions available after a shortcut conflict. Hide unavailable feature panels until usable.
- [ ] **D04** Verify the login item permission and denial paths on an installed build. Add language selection when translations ship and extend the sections below as their owners ship. Request permissions when the user enables a feature.
- [x] **D05** Offer Full cards, a Compact selectable list and Silent processing. Show image thumbnails, filename, progress, format, before/after dimensions and bytes, signed change, percent and hover actions. Show valid one-click conversions in a format bar or extension menu. Re-run from source on a new selection. Keep the prior result usable on failure. Video posters belong to M5.
- [x] **D05** Implement [result actions](../README.md#results) for Quick Look with Space, Copy, Save As, Reveal, Share, Rename, drag-out, Retry, resize, center crop, quality changes, stop, dismiss, restore the last dismissed card, Copy All and Clear All. Provide keyboard equivalents, configurable buttons, tooltips, corner placement, cursor display tracking and separate timers for files and copied results. Keep Silent results accessible from the menu.
- [ ] **D05** Verify external drag-out, successful versus cancelled drag dismissal, sharing, clipboard references, corner placement and both auto-hide timers in live apps. See [M6](#m6) for Compare and Fit.
- [x] **F03** Offer siblings, selected directories and app-owned temporary image exports, with collision previews and [safe name templates](../README.md#file-handling) such as `{name}-optimized.{ext}`, `{name}-{width}x{height}.{ext}` and `{year}/{month}/{name}.{ext}`. Confine expansions to the destination. Preserve active drags and clipboard references during cache cleanup. Reset edits to the untouched source. M5 owns the separate video policy. Actual in-place replacement requires [X03](#m13).

#### Drop and result defaults

| Input | Default | User control |
| --- | --- | --- |
| Drop | Optimize without changing format unless a conversion rule applies | Choose another available preset |
| Command during drop | Strong compression for this submission only | Remap or disable |
| Option during drag | Reveal at the cursor | Remap or require for reveal |
| Control during drag | Show preset zones when available in M8 | Hold or tap |
| Escape | Cancel the pending drop or clear selection | Leave completed files intact |
| 1–5 files | Full results | Force Compact or Silent |
| 6–30 files | Compact results | Configurable switch point |
| 31+ files or a folder | Batch window from M4 | Configurable threshold, manual window available for any selection |

#### Settings inventory

| Section | Controls | First delivery |
| --- | --- | --- |
| General | Launch at login, language, appearance, startup and menu behavior | M3 |
| File Handling | Output policy, templates, temporary files, original recovery | M3, X03 later |
| Images | Default format, compression mode, resize, metadata, color, animation | M3 |
| Drop Zone | Reveal, modifiers, exceptions, auto-copy, batch routing | M3–M4 |
| Floating Results | Full, Compact, Silent, buttons, placement, timers, previews | M3 |
| Performance | Worker and memory budgets, cache cleanup, acceleration | M3, M5 |
| Keyboard Shortcuts | Remap, disable, conflict detection, reset | M3, M9 |
| About | Version, repository, licenses and notices | M3 |
| Batch | Threshold, queue, defaults and saved configurations | M4 |
| Video | Container, codec, quality, FPS, audio and hardware options | M5 |
| Clipboard | Manual and automatic processing, Photos, limits and exclusions | M7 |
| Preset Zones | Grid, order, gesture and media-specific assignments | M8 |
| Pipelines | Step editor, validation, import, export and assignments | M8 |
| Conversions | Global, source and folder conversion rules | M9 |
| Automation | Trigger bindings, filters, exceptions, pause and pending jobs | M7, M9 |
| MCP | Opt-in setup, approved roots, client examples and diagnostics | M10 |
| Updates | Manual checks, optional schedule and upgrade policy | M12 |

**Exit** — Drop a file, change format, preview, copy and drag the actual result into another app. Check modifier release and Escape, a conflicting shortcut, excluded drag source and second monitor. Restore preferences after relaunch. Dismissing a card never deletes the file.

### M4

**Batch processing.** Let the user open a single native window from the menu, a large selection or a folder. Use the [Mac batch workflow](../README.md#batch-processing). Video settings and mixed execution belong to [M5](#m5).

- [x] **Q01** Add files and directories recursively with progress during discovery. Preserve relative directories on request. Handle inaccessible entries, repeated paths, name collisions, link cycles and unsupported media individually. Preview, sort, filter, select multiple rows and remove items before starting. Exclude generated outputs during discovery.
- [x] **Q02** Preview the effective settings and output path for each row. Resolve batch defaults, then media-type overrides, then selected-item overrides. Offer format, quality, resolution, destination and naming. Save presets per type or for the whole mix, restore recent settings and offer preset drop targets in the empty window. Freeze the effective revision for the full submission, including undispatched files.
- [x] **Q03** Keep a logical batch ID and stable item indices. Discover files incrementally, feed bounded engine slots as they free up and virtualize the list. An input set larger than the queue must run without manual splitting. Preserve the engine's capacity refusal for direct submissions. Never allocate one decoder, thumbnail or task per file up front.
- [x] **Q03** Show per-item and aggregate progress, success, skip, failure and cancellation totals, measured savings and a remaining-time estimate only when justified. Pause new dispatch, let active items settle, resume, cancel unfinished work, retry only failures or rerun selected originals with revised settings. A retry creates a new run and keeps earlier verified files.

- [ ] **Q01–Q03** Verify a live Finder drop onto a saved preset and repeat the [batch scenarios](../specs/fixtures/README.md#macos-image-batches) on a slow volume with limited space. Keep filesystem fault simulations separate from device checks.

**Exit** — Test 5, 6, 30 and 31 files, a small folder, a 100-item set with corrupt and duplicate names and a generated tree of at least 1,000 files. Test another job, pauses, cancellation during discovery, low disk space, a slow volume and preset edits mid-run. Require one outcome per accepted item, bounded resources, responsive scrolling and unchanged originals.

### M5

**Video processing.** Add a usable compatibility preset first. Expose container and codec separately. Allow only combinations supported by the selected backend.

| Container or interchange format | Read | Export target |
| --- | --- | --- |
| MP4, MOV | Yes | MP4/H.264 first, then supported combinations |
| WebM, MKV, M4V | Yes | Yes, per compatible codec |
| AVI, MPEG | Yes | Optional on demonstrated demand |
| Animated GIF | Yes | Video to GIF with explicit duration, dimensions and FPS |

- [x] **V01** Provide [MP4/H.264 compatibility export](../README.md#video-settings) and separate MOV and HEVC choices on Apple Silicon. Probe display dimensions, duration, rotation, sampled variable frame rate, color, HDR, tracks and codecs. Offer quality, bitrate and a long-edge limit. Reject unsupported tracks and HDR without publishing.
- [x] **V01** Keep source timing or cap FPS, including 30 and 60, while preserving duration. Handle silent sources, keep compatible AAC, convert to AAC or remove audio explicitly. Reopen outputs to verify frame timestamps, color, geometry and audio sync against the [video fixtures](../specs/fixtures/README.md#macos-video-and-mixed-batches).
- [ ] **V01** Complete remaining matrix directions and support AV1 and VP9 where available. Evaluate ProRes separately. Add encoding speed, crop, trim, frame extraction, watermarks and explicit HDR-to-SDR conversion. Warn before unsupported stream changes.
- [ ] **V01** Add half or quarter source rate, custom rates and speed changes with a choice of frame retention or dropping. Verify timing, audio sync and GIF interchange.
- [x] **V02** Offer Auto, Hardware and Software. Probe VideoToolbox at runtime on Apple Silicon, prefer hardware in Auto, allow software fallback and show the selected encoder. Explain unavailable forced choices. Bound concurrent encodes, stream samples, reap helpers and clean partials on failure or cancellation.
- [ ] **V02** Measure runtime, peak memory, disk use and UI response on representative large recordings. Force a hardware session failure and verify the full software retry on a live Mac.
- [x] **V03** Route movies through the Mac chooser and drop receiver. Provide video settings, separate output templates, posters, original and saved previews, and edits from source. Apply distinct settings and overrides to images and videos in mixed batches. Isolate failed rows.
- [ ] **V03** Verify a held Finder drag, live before/after previews, per-type preset drops and the remaining video format directions on the Mac.

**Exit** — Reopen and verify a rotated phone clip, a silent recording, a variable-rate clip, an HDR source and a GIF. Check duration, color, intended tracks and synchronization. Force missing codecs and hardware fallback, interrupt a long encode, then complete a mixed image/video folder with per-type presets and overrides.

### M6

**Advanced compression.** A size target is an upper bound on the final file. Give users separate controls for quality, dimensions and weight. See [Fit to Size and Compare](../README.md#fit-to-size-and-compare) and the [compression fixtures](../specs/fixtures/README.md#size-targets-comparison-and-adaptive-quality).

- [x] **S01** Offer 200 KB, 500 KB, 1 MB, 5 MB, 10 MB, 25 MB, 50 MB and custom limits. Use decimal KB/MB and binary KiB/MiB. Include container and audio overhead. Start every attempt from the source, search within quality, time and attempt limits, and reduce resolution only with permission. Check final bytes before commit. Return `target_unreachable` without publishing an oversized result.
- [x] **S02** Compare original and candidate at matched zoom with a draggable divider for images and time-aligned playback for video. Update a bounded preview as quality changes. Cancel stale renders, distinguish an estimate from verified bytes and keep preview generation separate from saving.
- [x] **S03** Add adaptive compression using local content heuristics for photos, illustrations, transparent graphics, text and UI screenshots. Explain the chosen settings. Respect a fixed format, explicit lossless request, alpha, color and size constraints. Offer manual overrides and keep aggressive compression available as a one-time choice.

**Exit** — Fit a feasible clip within 10,000,000 bytes and a transparent image within 200,000 bytes. Test decimal versus binary limits and an impossible target. Compare text, color and alpha samples on representative fixtures. Confirm rapidly changing quality cannot publish a stale preview.

### M7

**Clipboard and watched folders.** Allow explicit one-time use without enabling monitoring. See the [Mac controls](../README.md#clipboard-and-watched-folders) and [automation fixtures](../specs/fixtures/README.md#clipboard-and-watched-folders).

- [x] **T02** Watch only selected local folders, including optional screenshot and screen recording directories. Filter per media type by extension, filename, size, resolution, count and path exclusions. Wait for writes to settle, coalesce events, bound locked-file retries and skip generated, partial and temporary files. Offer pause, resume and a pending queue. An unavailable folder cannot stall other watches.
- [x] **T03** Support Paste, Optimize Once, opt-in clipboard optimization, copied Photos images and optional copy-back for drops and watched outputs. Configure format, compression, downscale by width, height or long edge, item limits and app exceptions. Keep no clipboard history. Ignore concealed or transient content where detectable. Compare the clipboard revision before writing and tag self-writes to avoid loops.

**Exit** — Copy a newer value during processing and leave it untouched. Test denied Photos access, excluded sources, one-time operation while monitoring is off, a recording still being written, a destination inside a watched folder, pause and restart. Exactly one eligible event should create one job.

### M8

**Presets and pipelines.** One named preset references a versioned, ordered pipeline. Every binding uses that same definition.

- [ ] **R03** Build a visual step editor with add, remove, reorder, duplicate, rename, delete, parameter validation and a planned output preview. Support versioned import and export, dependency inspection and an optional readable text view. An import is data only. Reject executable steps, cycles, incompatible types and broken references before any write.
- [ ] **R04** Offer Optimize, Compress, Convert, Fit to Size, Resize, Crop, Rotate, Flip, Trim, Change Speed, Remove Audio, Change FPS, metadata and GPS removal, Watermark, Rename, Copy and Save. Allow conditions on format, size, resolution and name. Move only generated outputs. Support authorized folder, clipboard and explicit system share destinations. Explain unavailable actions on headless routes before submission.
- [ ] **R04** Ship `web-ready`, `web-assets` (1920 px maximum, WebP quality 80, strip EXIF), `chat-video` (1080p, 30 FPS, H.264, 10 MB) and `private-photo` (strip location and private tags). Show one evolving result per pipeline and original source. Show which triggers use each preset.
- [ ] **R05** Reveal a reorderable two-by-two grid with Control held or tapped during a drag. Assign or create a compatible preset per cell. Default image choices are WebP, JPEG, 50% and under 1 MB. Default video choices are MP4/H.264, 1080p, remove audio and under 10 MB. For mixed drops offer only compatible plans or route to Batch. Preserve a discoverable keyboard alternative.

**Exit** — Round-trip a preset and run it from a zone, batch and context menu. Edit it mid-batch and confirm that only later submissions change. Reject an imported executable or invalid sequence without side effects. Prevent orphaned bindings on deletion.

### M9

**Automation and shortcuts.** Let users reproduce manual actions from an event and understand which rule ran.

- [ ] **T01** Offer configurable shortcuts for the drop zone, command palette, current clipboard, last or selected presets, aggressive optimization and pause. Include keyboard actions for Quick Look, rename, resize (digits 1–9 for 10–90%), speed, stopping one or all jobs, dismissing, bringing back results and resetting to the original. Detect conflicts, allow disabling and release registrations on exit.
- [ ] **T04** Build conversion rules from one or more source formats to a target, quality or codec and output policy. Evaluate explicit actions first, then the most specific matching watched folder, then an input binding, then global defaults. Apply one plan to the original. Flag same-priority overlaps, cycles and incompatible settings before enabling. Preview which rule and destination would win.
- [ ] **T04** Let users attach pipelines to clipboard, drop zone, preset zones, selected folders and completed screen recordings. Reuse M7 filters. Allow pre-processing and post-processing steps in one validated plan. Support pause, source-specific exceptions and viewing the effective pipeline on a result.
- [ ] **T05** Add a searchable Quick Commands window for conversion, size targets, resize, metadata, GIF and named pipelines. Offer Finder Quick Actions and Apple Shortcuts actions for Optimize Media and Run Preset using App Intents where supported. Preserve the manual path when an integration is denied or unavailable.

**Exit** — Test HEIC to JPEG at quality 85 globally, a folder-specific WebP rule at 80 and an explicit AVIF export on the same input. Confirm the preview and output agree and that only one job runs. Try an opposing conversion rule, a shortcut conflict and a missing permission. Verify rule edits and output events cannot trigger a loop.

### M10

**CLI and MCP.** Extend [A01](#command-examples) using the existing `plims` executable, the shared operation registry and the original `plim_` tool prefix. Keep the public examples versioned if an interface changes. Preserve the restrictions from the first exposed tool.

#### Command extensions

- [ ] **A02** Provide the commands below with typed options, discoverable help, JSON output, diagnostics on stderr and stable exit codes. Dry-run recursive batches without writes. Check invalid options, backend absence, partial success, cancellation and closed-GUI execution. Keep CLI watch configuration outside MCP.

```sh
plims compress ./input/demo.mov --target 10MB --output-dir ./out
plims convert ./input/photo.png --to webp
plims resize ./input/photo.jpg --width 1920
plims optimize ./input --recursive --output-dir ./out --dry-run --json
plims presets list --json
plims watch ./input --preset web-ready --output-dir ./out
plims mcp serve --read-root ./input --write-root ./out
```

#### MCP tools

- [ ] **A02** Implement `plims mcp serve` over stdio with a maintained SDK such as Rust `rmcp`. Negotiate protocol and capabilities. Reserve stdout for protocol messages, send redacted diagnostics to stderr and declare bounded input and output schemas. Use session job IDs regardless of optional protocol extensions. Expose the first five tools after A03, then the remaining operations.

| Tool | Observable behavior |
| --- | --- |
| `plim_inspect` | Report permitted metadata and actions for an approved input. |
| `plim_list_presets` | List stable IDs, revisions, accepted inputs, constraints and available backends. |
| `plim_run_pipeline` | Resolve a trusted saved preset, validate all inputs and return a dry-run plan or session job ID. |
| `plim_get_job_status` | Report phase, progress, per-item results, warnings and typed errors for a session job. |
| `plim_cancel_job` | Repeat cancellation idempotently and return the actual final state when known. |
| `plim_compress`, `plim_convert`, `plim_resize`, `plim_crop` | Submit typed operations with allowed options and a relative output destination. |
| `plim_optimize`, `plim_fit_to_size` | Submit a bounded batch or a byte-constrained job. Check per-item completion metrics. |

#### Agent access

M10 carries the foundation's former tasks 7.2–7.8 and the MCP portions of 8.3 and 8.5. Windows-specific cases belong to M11.

- [ ] **A03** Start with no implicit filesystem access. Resolve explicit process-owner read and write roots at startup. Accept only paths relative to those roots. Never allow calls to redefine them. Keep default outputs inside the write root even when the source is elsewhere. Exclude general browsing, arbitrary destinations, shell access, clipboard access, watch configuration and arbitrary pipeline scripts.
- [ ] **A03** Revalidate authority at input open and output commit using platform handles. Reject unprovable containment, traversal, escaping links, aliases and swapped or missing components. Apply scope checks to helpers, sidecars, imported presets and nested references. Keep private intermediates in Plims-owned storage. Return only permitted relative paths and requested metadata. Never expose host details on denial, send media to a model by default, edit code or delete originals.
- [ ] **A03** Define and test finite limits for client jobs, recursion, items, total bytes, decode cost, parallel encodes, response size and retention. Reject foreign job IDs. On disconnect stop intake, cancel outstanding work, reap workers, release handles and remove owned partials while retaining committed exports. Exercise each limit at and just beyond its boundary.
- [ ] **A02, A03** Provide opt-in MCP setup in Settings, including project-specific examples for Codex and other compatible clients, manual commands and status. Use real absolute executable and directory paths in installed examples. Test only with disposable client configuration and temporary roots.

**Exit** — With the GUI closed, launch a test package from a real client. Initialize, discover tools, inspect and dry-run a directory of transparent assets, submit for 200 KB each, poll, compare against CLI results and cancel a video twice. Test invalid types, conflicting targets, unknown preset, missing roots, inaccessible destinations, indirect inputs, concurrent claims, cross-session access and disconnect after one commit. Confirm protocol-only stdout, bounded errors and untouched originals.

### M11

**Windows 11 x64, deferred.** Resume separately when Windows development is requested. Reuse the same fixtures, catalog, engine and acceptance properties. Existing probe code does not establish Windows readiness.

- [ ] **W01** Resume former tasks 3.3, 3.4, 3.6, 4.2 and 4.3. Connect the native host to Rust, verify dimensions and typed failures, handle teardown, PE architecture and clean locked tests on native Windows 11 x64 with the [Windows script](../scripts/check-windows.ps1). Compare fixtures with Mac results. Cross-compilation cannot satisfy this check.
- [ ] **W02** Resume 6.2, the Windows part of 6.3 and 8.2. Build the tray, chooser, settings, configurable shortcuts, equivalent shell actions, passive drop, results and Batch in egui/eframe with windows-rs. Test a held Explorer drag across mixed-DPI displays, focus, cancellation, terminal cards and actual file reveal/copy. Add a custom OLE target only for a reproduced gap. Register and revoke it on the owning thread.
- [ ] **W03** Resume 8.4 and cross-platform 8.5. Exercise media, automation, CLI and MCP with the GUI closed for headless tests. Include junctions, permission denial and scoped writes. Probe NVENC, Quick Sync and AMF by availability and verify software fallback. Document platform-specific differences and unavailable codecs.

**Exit** — Compare Explorer, Finder, CLI and client results for media properties, effective presets, safety, cancellation, error semantics and bounded resource use. This gate applies exclusively to Windows shipment.

### M12

**Distribution and updates.** Ship each verified platform independently. When both ship the same release, use one version and separate installers.

- [ ] **L01** Run native GitHub Actions for the release target with pinned toolchains, locked Rust tests, native smoke checks and dry-run packaging. Keep secrets out of pull requests. Audit codec build options, fonts, licenses, notices and corresponding source obligations against GPLv3. Require clean installation without developer tools or system FFmpeg.
- [ ] **L02** Produce `Plims-<version>-macos-arm64.dmg` and `SHA256SUMS`. Add `Plims-<version>-windows-x64.exe` and its checksum only when Windows qualifies. Verify nested binaries, architectures, checksums and signatures. Keep ad hoc Mac builds distinct from Developer ID and notarization. Explain Gatekeeper or unsigned Windows warnings. Fail visibly when a requested signing profile is unavailable. Never weaken OS protections.
- [ ] **L03** Document tested features, installation, uninstallation, permissions, CLI/MCP paths, known limits and the support matrix in English. Verify launch, Web ready, a batch, client initialization from installed locations, relaunch and uninstall with originals preserved. Test minimum OS coverage separately from deployment targets. Dry-run a GitHub release. Publish only on explicit instruction.
- [ ] **U01** After installation passes, offer manual and optional scheduled update checks using Sparkle on Mac and a maintained updater for a future Windows build. Exclude media and paths. Verify signed metadata and packages. Reject tampered, downgraded or incompatible updates. Defer restarts during jobs, preserve settings and recipes, and recover from interruption.

**Exit** — Test a clean install, a real upgrade and failure recovery on the target platform. Disable scheduled checks and verify that scheduled network activity stops. Unverified platforms stay out of release claims.

### M13

**Advanced features.** Evaluate each follow-up independently. None blocks a Mac release.

- [ ] **X01** Add multi-output export in `export-media-variants`. From one original produce full-size WebP and AVIF within 1920 px, a 768 px mobile version and a 320 px thumbnail. Plan distinct names and report each variant independently. Retry a failed branch without overwriting successful siblings.
- [ ] **X02** Evaluate P2 image targets in `extend-specialty-formats` using the [image matrix](#image-format-matrix) and consider ProRes for professional video workflows. Require variant-specific capabilities, redistribution review, malformed-input handling and property tests.
- [ ] **X03** Consider opt-in replacement in `restore-backed-up-originals` only with a separate amendment to [F01](specs/file-safety/spec.md#requirement-f01-preserve-sources-and-select-destinations). Require an independently verified backup, explicit retention and cleanup, atomic recovery and single/batch restore tests before enabling it. Refuse replacement on low disk, backup failure or external source changes. Keep separate output as the default and agent originals protected.
- [ ] **B04** In `support-windows-arm64` require native Windows ARM hardware, verified codecs, installation, architecture inventory and the Windows desktop and client suite before a separate release decision.

**Exit** — Validate each promoted change against its own fixtures and failure paths before advertising it.

## Technical references

- [OpenSpec CLI](https://github.com/Fission-AI/OpenSpec/blob/main/docs/cli.md) and [workflow examples](https://github.com/Fission-AI/OpenSpec/blob/main/docs/examples.md)
- [MCP tools](https://modelcontextprotocol.io/specification/latest/server/tools), [transports](https://modelcontextprotocol.io/specification/latest/basic/transports) and [Rust SDK](https://github.com/modelcontextprotocol/rust-sdk)
- [UniFFI](https://mozilla.github.io/uniffi-rs/), [Apple AppKit drag and drop](https://developer.apple.com/documentation/appkit/drag-and-drop) and [Windows Shell data transfer](https://learn.microsoft.com/en-us/windows/win32/shell/datascenarios)
- [FFmpeg documentation](https://ffmpeg.org/documentation.html), [build and licensing information](https://ffmpeg.org/legal.html) and [Sparkle](https://sparkle-project.org/documentation/)
