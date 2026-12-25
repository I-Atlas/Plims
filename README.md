# Plims

Plims is a free, open-source desktop utility for local image and video processing. The first target is macOS 14 or later on Apple Silicon. All planned features, including batch processing and MCP, are free. No account, telemetry or cloud processing.

## Development status

**Available in the Mac development build** — Use [Web ready](#web-ready) for a one-step WebP export, [choose image settings](#image-settings) for PNG, JPEG and WebP, or [export MP4 and MOV](#video-settings). The [Mac app](#macos-app) includes a floating drop zone, per-file results, [size limits and comparison](#fit-to-size-and-compare), a [mixed batch window](#batch-processing) and [clipboard and folder automation](#clipboard-and-watched-folders). The CLI supports local inspection and Web ready.

**Planned** — [Additional image formats and editing](openspec/roadmap.md#m2), [more video codecs and editing](openspec/roadmap.md#m5), [reusable pipelines](openspec/roadmap.md#m8), [automation rules](openspec/roadmap.md#m9) and [MCP](openspec/roadmap.md#m10). The [Windows client](openspec/roadmap.md#m11) is deferred independently.

See the [current Mac checklist](openspec/changes/validate-media-foundation/tasks.md) and [product roadmap](openspec/roadmap.md#delivery-order) for acceptance criteria and planned work.

### macOS app

After running the [Apple Silicon build and checks](#apple-silicon), launch the local development build from the repository root.

```sh
open target/macos/release/Plims.app
```

Plims starts in the menu bar without a Dock icon. Click the inward arrows and choose **Show Plims**, **Choose Files…**, **Open Batch…** or **Settings…**. Images default to **Optimize**, which keeps the input format and skips larger results. Videos default to MP4 with H.264. Select **Web ready** for the original lossless WebP preset.

- Open the panel with **Control–Option–W**. Remap or disable it from the menu or **Settings → Keyboard Shortcuts**. A registration conflict leaves the menu and chooser available.
- **Settings → Drop Zone** controls automatic reveal for Finder drags. A supported filename brings up a small target beside the pointer. Option positions it under the pointer. Choose **With modifier** to require that key or **Manually** to turn automatic reveal off. You can exclude source apps, change both modifier keys, pin the panel and enable copy after a drop.
- Hold Command on drop for one stronger JPEG or WebP export at quality 60. For video this caps quality at 55 or reduces a selected bitrate by 25%. PNG and Web ready stay lossless. The app routes movie extensions to the video reader and validates media content before processing.
- **Settings → Images** and **Settings → Video** set independent defaults for new work. Changes in the panel apply to the current session. A submission captures its options when you drop files or open the chooser.
- **Settings → General** offers System, Light or Dark appearance, opening the panel on launch and macOS login item registration. The app currently ships English text. If macOS declines a login item, launch Plims manually.
- **Settings → Performance** sets one to four workers and 64–512 MiB of image memory per worker on the next launch. **Reset Settings…** restores defaults, including the shortcut and launch behavior. Saved files stay in place.

#### Results

The panel shows Full cards by default and switches to Compact at six results. **Settings → Floating Results** changes the threshold, presentation, corner, display, quick actions and separate hide delays for files and copied results. **Silent** keeps results in the menu under **Show Results**. Closing the panel leaves jobs running. Quitting cancels unfinished work and drains the worker queue.

Select a result to inspect dimensions, bytes and signed change. Images have format buttons and a **Convert Original** menu. Video cards show a poster and the selected encoder. Use **Quick Look Original** and **Quick Look** to inspect the two movies. **Edit Export…** changes size, quality or destination. Each run reads the original. A successful edit replaces its card and keeps the previous file. A failed edit leaves the previous card usable. **Run Initial Settings** restores the first submission’s choices.

Drag the thumbnail to another app, double-click it for Quick Look or open the result menu to share, rename or save a separate copy. Save As and Rename require an unused name. Dismiss and Clear All keep files. The last dismissed item can be restored during this session.

| With the panel focused | Action |
| --- | --- |
| ⌘V | Paste copied images into temporary results |
| ⌘O / ⌘, / ⌘W | Choose files / Settings / hide |
| ← → / ↑ ↓ | Change the visible action / select a result |
| Space / ⌘C / ⌘R | Quick Look / copy file / reveal in Finder |
| Return / ⇧⌘S | Rename selected result / save a copy |
| ⌘K / ⌘F | Compare with original / fit to size |
| ⌘E / ⇧⌘R / ⌘. | Edit / retry from original / cancel that job |
| Delete / ⌘Z | Dismiss / restore last result |
| Escape | Close preview, clear selection or hide the panel |

#### Clipboard and watched folders

Plims starts with monitoring off and no watched folders. **Pause Automation** in the menu suspends both automatic workflows. Manual actions remain available.

| Action | Where to find it | What happens |
| --- | --- | --- |
| Paste | Plims menu, **Settings → Clipboard** or ⌘V in the panel | Process copied images with the current panel settings. View temporary files in Results and use Save As for a permanent copy. The clipboard stays unchanged. |
| Optimize Once | Plims menu or **Settings → Clipboard** | Replace the copied images using the Clipboard settings. This works with monitoring off. |
| Automatically optimize copied images | **Settings → Clipboard** | Process new copies while Plims runs. Enabling or resuming skips the current clipboard. |
| Add Folders… | **Settings → Automation** | Choose up to 16 local folders, including screenshot or recording locations. Only new and changed files in these folders and their subfolders are eligible. |

**Clipboard.** Choose PNG, JPEG or WebP, compression and an optional maximum width, height or long edge. The default is balanced WebP at the original dimensions. The item limit is one by default and can increase to eight. Plims leaves the entire copy intact if any item fails, the selection exceeds the limit or a newer copy arrives. WebP includes a PNG representation for apps that need it. Clipboard writes are tagged to prevent repeat processing.

Plims accepts supported local image files and copied still images, including upright, single-page, 8-bit RGB or RGBA TIFF data. Enable **Include images copied from Photos** to use an image provided by Photos. Plims never browses the Photos library. If Photos cannot provide image data, export a file and use Choose Files. App exclusions use the source information supplied with the copy and the foreground app when Plims observes it. macOS does not always identify the originating app. Plims skips detectable concealed, transient and remote copies.

Clipboard-only conversions keep no history. Their private input and output files are removed after the operation. Explicitly pasted cards retain a working source for editing until dismissed or the app quits. Dismissing a pasted card releases the source without putting it in Restore Last Result. The temporary export stays available for [cache cleanup](#file-handling).

**Watched folders.** Saved Images, File Handling and Video settings determine the export. For each media type, filter by extension, filename substring, byte range, long edge in pixels and relative path exclusions. Limits apply separately to images and videos in each scan of a folder. By default Plims considers up to 16 new or changed files of each type per scan. Choose 1–64. Additional matches in that scan are skipped. The pending list holds up to 256 files per folder.

Plims waits for two quiet checks about a second apart and probes the media before submitting it. It makes up to four attempts when a file is locked, unreadable or the queue is full. A new edit starts a new check. Hidden, partial and generated files, links and nested packages are skipped. Watch roots must support extended attributes. Trees over 50,000 entries are unavailable. Other folders keep running.

**Pause automation** keeps pending filenames for the selected folders across relaunch. Resume rechecks that those files still exist and match. Already submitted folder jobs can finish while paused. The panel retains the latest 64 finished watched results alongside manual cards. Older files stay on disk. Optional copy-back in **Drop Zone** and **Automation** copies file references only if the clipboard is still on the same revision.

#### Batch processing

Choose **Open Batch…** from the Plims menu or press **⌘B** while Plims has focus. Add files or folders with **Add…** or drop them into the window. The regular chooser and drop zone open Batch for folders, mixed image and video selections or 31 or more files. Smaller selections of a single type use floating results. Adjust the threshold in **Settings → Batch**.

1. Review the list while Plims scans subfolders. **Stop Scan** keeps rows already found. Sort by Original or Status, filter by name, path or state, then select rows with Shift or Command. Double-click for Quick Look. The minus button removes selected rows without changing files.
2. Choose the action, format, quality, resolution, destination and name in **Batch**. A change in **Images** or **Videos** overrides the defaults for that media type. **Selected** assigns a complete set of settings to the selected rows. Clear those overrides to inherit broader changes. To mirror subfolders under a chosen output folder, enable **Keep subfolders**. Hover over a path to see it in full. Previews are advisory and the final filename can change if another writer claims it first.
3. Choose **Presets → Save Preset…** to save the batch configuration, images only or videos only. Drop files onto a preset in an empty window or choose **Restore Last Settings** in the presets menu. These choices exclude input paths and individual row overrides. Manage saved presets and recent settings in **Settings → Batch**.
4. **Start Batch** processes all new rows, including those hidden by a filter. **Run Selected** processes just the selection. Each run freezes its settings before dispatch. **Pause** lets admitted jobs finish and holds back the rest. **Cancel** stops unfinished work and keeps verified results. Closing the window keeps the batch running. Reopen it from the menu.
5. The footer summarizes the latest run. **Retry Failed** starts a new run for failed rows only. To change a successful export, select the row, revise its settings and use **Run Selected**. Every attempt reads the original. Earlier files remain on disk. Use the folder icon to reveal a saved result.

The batch window feeds up to eight jobs at a time into the shared engine by default. **Settings → Batch** allows 1–16 outstanding jobs and **Performance** controls actual worker parallelism. Direct submissions retain the [engine capacity limit](#engine-limits-and-file-handling). The table requests previews for visible rows and runs one preview decode at a time.

Folder scans stop at 64 directory levels. Links, repeated paths, inaccessible entries and unsupported files are reported individually. Scans skip the chosen output subtree, staging files, standard Plims export names and files carrying the macOS `org.plims.generated` marker. On volumes without extended attributes, custom names outside known output folders can reappear. You can still add a previous export explicitly.

#### File handling

**Settings → File Handling** chooses siblings, an existing local folder or app-owned temporary exports for images. Videos have an independent destination and template in **Settings → Video**. Use **Save to** in the panel for a one-off destination. Leave the template empty for `photo.plims.webp`, or use `{name}-optimized.{ext}`, `{name}-{width}x{height}.{ext}` or `{year}/{month}/{name}.{ext}`. Width and height describe the output. Year and month use UTC at submission. A custom name must end in `.{ext}` and can include up to three relative subfolders. Collisions add a numeric suffix. Previews never reserve a filename.

Temporary exports live in the user cache under `org.plims.Plims/Exports`. Use **Save As** for a permanent copy. **Clear Temporary Exports…** checks ownership and keeps edited files, active cards, the restorable card, current drags and clipboard references. Plims keeps its staging journal in `~/Library/Application Support/Plims/Stages`.

### Image settings

| Action | Accepted images | Result |
| --- | --- | --- |
| Web ready | PNG, JPEG | Lossless WebP within 1920 × 1920, saved beside the source by default. |
| Optimize | PNG, JPEG, WebP | Keep the format and dimensions. Re-encode PNG and WebP losslessly or JPEG at quality 82. Skip a larger result. |
| Convert | PNG, JPEG, WebP | Export PNG, JPEG or WebP at the original display dimensions. |
| Resize | PNG, JPEG, WebP | Export to the chosen format. Limit the long edge, width, height, bounding box or percentage (1–100). Preserve proportions and never enlarge. Choose Center crop for exact output pixels within the oriented source. |

Convert and Resize offer **Balanced** (82), **Strong** (60), **Adaptive** and **Custom** (1–100) for JPEG and WebP. WebP also offers **Lossless**. PNG always uses lossless compression. To convert a transparent image to JPEG, choose a white or black background explicitly. The default rejects that item without creating a file.

**Adaptive** examines each original locally and keeps the selected format. Photos start at quality 82. For illustrations, transparent graphics, text and UI screenshots, Adaptive prefers lossless WebP. If a size limit rules that out, it tries quality 90 for graphics or 94 for text and UI. JPEG uses those same starting qualities. The result menu explains the decision and shows the final lossy quality. Choose **Lossless** to require it, or use **Custom** to set the starting quality yourself.

All exports strip EXIF, including GPS, and apply orientation once. Supported RGB ICC profiles travel with the image. Use [Results](#results) to try another setting.

### Video settings

Drop a local MP4, MOV or M4V, or select it with **Choose Files…**. The film button in the floating panel changes the current session. **Settings → Video** saves defaults. **Edit Export…** starts again from the original recording.

| Control | Behavior |
| --- | --- |
| Container and codec | MP4 with H.264 is the compatibility default. Select MOV or HEVC independently. The Mac checks VideoToolbox for the requested codec and dimensions at runtime. |
| Quality or bitrate | Quality 1–100 estimates an average bitrate from the codec, output dimensions and frame rate. A fixed bitrate overrides the estimate. Neither guarantees a particular file size. Enable **Skip larger results** to discard a larger candidate. |
| Long edge | Keep the original display size or fit a bound without upscaling. Output sides round down to even pixels. Quarter-turn rotation is preserved. |
| Frame rate | Keep source timing or cap at 15, 24, 25, 30, 50 or 60 fps. The encoder drops frames on the original timeline and retains playback duration. |
| Audio | Keep compatible AAC, convert mono or stereo to AAC, or remove audio explicitly. Silent input stays silent. The app rejects an incompatible track instead of silently removing it. |
| Encoder | **Auto** tries hardware first and can retry from the source with software. **Hardware** and **Software** require the selected mode. A missing encoder fails that row only. |

The first Mac adapter accepts one self-contained SDR video track and at most one audio track. It rejects HDR, alpha, protection, unsupported transforms and extra tracks, including timed metadata in some phone recordings. Global metadata is omitted. VideoToolbox and AVFoundation are part of macOS. Plims does not require a separate FFmpeg installation. WebM, MKV, GIF export, HDR conversion and advanced editing remain on the [M5 roadmap](openspec/roadmap.md#m5).

The bundled helper probes rotation, duration, nominal rate, color and track formats. It samples up to 384 frame intervals to flag variable timing. Before publication it reopens the encoded movie, decodes the retained tracks and checks geometry, codec, color tags, frame timestamps and audio timing. See the [synthetic clips](specs/fixtures/README.md#macos-video-and-mixed-batches).

### Fit to Size and Compare

Choose **Fit to Size** in Optimize, Convert, Resize or Video settings, including batch overrides. To refit an existing result, select it and press **⌘F**. For Web ready this opens an editable lossless WebP export with the same 1920 × 1920 bounds.

- Pick **200 KB**, **500 KB**, **1 MB**, **5 MB**, **10 MB**, **25 MB**, **50 MB** or **Custom**. The app displays the exact byte limit. For example, 200 KB allows 200,000 bytes and 200 KiB allows 204,800. Custom limits accept KB, MB, KiB and MiB, with up to six decimal places rounded down to whole bytes.
- The limit applies to each complete file, including profiles, container data and retained audio. Plims first adjusts lossy quality or video bitrate. Enable **Allow smaller dimensions if needed** to permit further downscaling. An explicit lossless request stays lossless. If no candidate fits within the search budget, the job reports `target_unreachable` and leaves previous results intact.
- Select a saved result and press **⌘K**. For images, drag the divider, zoom up to 8× and pan both sides together. For JPEG or lossy WebP, move **Quality** to preview a change. For lossless WebP choose **Try Lossy WebP** first. **Reset** returns to the saved file. Only **Export Copy** starts a new export from the original.
- The preview estimates size from a sample up to 1280 pixels on the long edge, before applying the size limit. The saved byte count is verified. For video, Compare plays the original and saved movie side by side on one muted timeline. Use **Edit Export…** to change video quality.

### Web ready

Run these commands from the repository root after building the workspace. The desktop app can stay closed.

```sh
mkdir -p target/out
target/debug/plims inspect specs/fixtures/rotated.jpg --json
target/debug/plims pipeline run web-ready specs/fixtures/landscape.png specs/fixtures/rotated.jpg --output-dir target/out --json
```

**Web ready** applies EXIF orientation once and fits the display image inside 1920 × 1920 without upscaling. It averages colors in proportion to their alpha coverage, then encodes the resulting 8-bit channels as lossless WebP. The engine decodes the staged image and checks the format, dimensions and every RGBA sample before publishing.

Omit `--output-dir` to create a sibling such as `photo.plims.webp`. An explicit directory must already exist. Existing files are preserved, with collisions producing names such as `photo.plims-1.webp`. Explicit conversion keeps a larger output and reports the increase.

The CLI waits for completion. In JSON mode stdout contains a single result and diagnostics go to stderr. Pipeline items follow input order and use zero-based indices. Each published item includes the measured input and output metadata, size change and actual destination. Ctrl+C cancels unfinished conversions and preserves published files.

| Exit code | Meaning |
| --- | --- |
| 0 | Success |
| 2 | Invalid request, including an unknown preset or a batch over capacity |
| 3 | Processing failed for all items or the engine could not start |
| 4 | Partial batch failure |
| 130 | Cancellation of unfinished work, even if some items already completed |

### Apple Silicon

Use a native arm64 shell on macOS 14 or newer with Xcode selected, Swift 6 and rustup on PATH. The workspace pins Rust and Cargo **1.100.1** with Clippy and rustfmt. The first build needs registry access or a populated Cargo cache.

```sh
rustup toolchain install 1.100.1 --profile minimal --component rustfmt,clippy
cargo build --workspace --locked
cargo run --locked --bin plims -- --help
cargo run --locked --bin plims -- inspect specs/fixtures/corners.png --json
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --locked
./scripts/check-macos.sh
```

If `rustc +stable --version` already reports 1.100.1, you can use `export RUSTUP_TOOLCHAIN=stable` in this shell and skip the installation command. The Mac check verifies the exact compiler version and `aarch64-apple-darwin` host.

The Mac script builds the native PlimsVideo helper, generates UniFFI bindings from the Rust dylib and builds Debug and Release products under `target/macos`. It signs the local app ad hoc, exercises the menu, panel, preferences, naming, cache protection, card actions, batch routing, folder discovery, watched inputs, clipboard revisions, large runs and job bridge, and checks every Mach-O for a single arm64 slice and a macOS 14.0 deployment target, then compares CLI and Swift results. A separate Swift check decodes the exported WebPs with ImageIO to verify their geometry, orientation and transparency. Run `./scripts/test-macos.sh` for the standalone Swift lifecycle, shortcut and architecture tests. The video tests check probe results and independent encoder availability. A shell without codec services exercises typed failures. Verify actual encoding from the app on a Mac with VideoToolbox access. Automated placement and file handoff tests are separate from live Finder drag and multi-display checks.

```sh
target/macos/release/Plims.app/Contents/MacOS/Plims specs/fixtures/portrait.png
target/macos/release/plims inspect specs/fixtures/corrupt.png --json
```

Passing an image path to the app executable runs the original terminal probe. Expect a 2 × 3 PNG from the first command and `{"error":"corrupt_media"}` with exit 3 from the second. CLI syntax errors exit 2. Diagnostics go to stderr. See the [synthetic cases](specs/fixtures/README.md) for all expected properties.

### Windows 11 x64

The existing console probe is experimental. Its native checks belong to the deferred Windows track. To verify it later, use native x64 PowerShell 7, MSVC C++ build tools, the Windows SDK and rustup with host `x86_64-pc-windows-msvc`. From the repository root run `./scripts/check-windows.ps1`. It builds the direct Rust console probe with the `native-host` feature, checks the host and PE architecture, runs the shared suite and compares success and failure with the CLI. Native Windows results remain pending.

### Engine limits and file handling

- An engine defaults to two workers and 64 waiting items. Configuration allows 1–16 workers and 0–4096 waiting items. An over-capacity submission fails before any item starts.
- Each image worker permits 32 MiB of input, 24 million pixels, 256 MiB of image memory and a 64 MiB staging file by default. Image accounting includes encoded input, live pixel buffers, a 16 MiB codec allowance and conservative estimates for JPEG coefficients and WebP encoding. A large image can reach the memory limit before the pixel limit. Individual decoded rows are limited to 2 MiB. Process overhead is separate.
- A 30-second cooperative deadline applies per image attempt. Only timeouts retry, once by default. Fit to Size shares one deadline across up to ten image measurements and the final encode, with no timeout retry. Video fitting allows up to six passes within the video deadline. Every trial uses the original media. Cancellation and deadlines are checked between file chunks, rows and phases. Blocking system calls and individual codec calls can overrun the deadline. The worker checks cancellation again before publication.
- Up to two video jobs run concurrently within the worker limit. Video accepts at most 32 GiB of input, 9 million pixels, 4096 pixels per side, 240 fps and 24 hours of media. Probes time out after 15 seconds and video jobs after two hours. The helper streams frames and the engine monitors an 8 GiB output limit. Keep space for a private candidate in Application Support and a second copy on the destination volume during publication. Cancellation stops the helper and removes private files.
- Catalogs use schema 1 with a 1 MiB read limit and at most 64 expanded actions including references. Jobs freeze the effective plan on submission.
- The engine stages on the destination volume, verifies decoded samples and makes a hard link with exclusive creation. It tries up to 100 names. Filesystems without hard links return a write error. Pass an existing private state directory for ownership records. On Unix, call `plims_core::output::recover` with that directory at startup. Other platforms retain uncertain abandoned files.

### Codec selection

The Rust adapters run locally and accept no shell arguments or network protocols. Animated image input is unsupported. Inspect the resolved build with `cargo tree -p plims-media --locked -e features`.

- `png` 0.18.1 reads still PNGs, including Adam7, and writes lossless PNGs. Its optional features are disabled. The DEFLATE path uses fdeflate, flate2 and miniz_oxide.
- `zune-jpeg` 0.5.17 reads JPEG scanlines in strict mode with the default CPU features, including NEON on Apple Silicon. The engine checks dimensions and memory before decoding pixels.
- `image` 0.25.10 provides EXIF orientation parsing and JPEG encoding. The locked `image-webp` 0.2.5 adapter reads still WebP and writes both lossy and lossless WebP. The lossy path replicates edge pixels to complete VP8 blocks and keeps the original display bounds and alpha plane.
- `plims inspect` accepts all three still formats. The `web-ready` preset keeps its revision 1 input contract of PNG and JPEG. The new manual actions are available from the Mac panel.

Every image export is decoded before publication. Lossless output must match the transformed samples exactly. Lossy verification compares geometry, color profile and exact alpha, then limits mean absolute 8-bit luma error over visible pixels to `78 − floor(2 × quality / 3)`. The [fixture suite](specs/fixtures/README.md) also checks color samples and geometry with independent decoders.

The current adapters carry RGB ICC profiles up to 1 MiB without color conversion. Manual exports accept 16-bit PNG only for unscaled PNG output. Unsupported color descriptions, JPEG gain maps, multi-picture JPEG and animated inputs fail closed. HEIC/HEIF, AVIF, GIF, TIFF, BMP and JPEG XL have no integrated, verified reader or writer in this build. The [format matrix](openspec/roadmap.md#image-format-matrix) lists targets for later work.

Plims uses [GPLv3](LICENSE). The image codecs offer MIT licensing. Before bundling, retain the applicable copyright and license notices, review all locked dependency notices and supply the corresponding source for the distributed GPL build. The native products are development builds.
