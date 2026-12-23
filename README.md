# Plims

Plims is a free, open-source desktop utility for local image and video processing. The first target is macOS 14 or later on Apple Silicon. All planned features, including batch processing and MCP, are free. No account, telemetry or cloud processing.

## Development status

**Available in the Mac development build** — Use [Web ready](#web-ready) for a one-step WebP export, or [choose image settings](#image-settings) for PNG, JPEG and WebP. The [Mac app](#macos-app) has a menu bar icon, a configurable shortcut, a floating drop zone, searchable settings and per-file results. The CLI supports local inspection and Web ready.

**Planned** — [Additional image formats and editing](openspec/roadmap.md#m2), [large batches](openspec/roadmap.md#m4), [video](openspec/roadmap.md#m5), [size targets](openspec/roadmap.md#m6), automation and [MCP](openspec/roadmap.md#m10). The [Windows client](openspec/roadmap.md#m11) is deferred independently.

See the [current Mac checklist](openspec/changes/validate-media-foundation/tasks.md) and [product roadmap](openspec/roadmap.md#delivery-order) for acceptance criteria and planned work.

### macOS app

After running the [Apple Silicon build and checks](#apple-silicon), launch the local development build from the repository root.

```sh
open target/macos/release/Plims.app
```

Plims starts in the menu bar without a Dock icon. Click the inward arrows and choose **Show Plims**, **Choose Images…** or **Settings…**. The first action is **Optimize**, which keeps the input format and skips larger results. Select **Web ready** for the original lossless WebP preset.

- Open the panel with **Control–Option–W**. Remap or disable it from the menu or **Settings → Keyboard Shortcuts**. A registration conflict leaves the menu and chooser available.
- **Settings → Drop Zone** controls automatic reveal for Finder drags. A supported filename brings up a small target beside the pointer. Option positions it under the pointer. Choose **With modifier** to require that key or **Manually** to turn automatic reveal off. You can exclude source apps, change both modifier keys, pin the panel and enable copy after a drop.
- Hold Command on drop for one stronger JPEG or WebP export at quality 60. PNG and Web ready stay lossless. The panel and chooser use the same validated settings. The engine identifies files by content even if the extension is wrong.
- **Settings → Images** sets defaults for new work. Changes in the panel apply to the current session. A submission captures its options when you drop files or open the chooser.
- **Settings → General** offers System, Light or Dark appearance, opening the panel on launch and macOS login item registration. The app currently ships English text. If macOS declines a login item, launch Plims manually.
- **Settings → Performance** sets one to four workers and 64–512 MiB of image memory per worker on the next launch. **Reset Settings…** restores defaults, including the shortcut and launch behavior. Saved files stay in place.

#### Results

The panel shows Full cards by default and switches to Compact at six results. **Settings → Floating Results** changes the threshold, presentation, corner, display, quick actions and separate hide delays for files and copied results. **Silent** keeps results in the menu under **Show Results**. Closing the panel leaves jobs running. Quitting cancels unfinished work and drains the worker queue.

Select a result to inspect dimensions, bytes and signed change. Use its format buttons or **Convert Original** menu for another export. **Edit Export…** changes size, quality or destination. Each run reads the original. A successful edit replaces its card and keeps the previous file. A failed edit leaves the previous card usable. **Run Initial Settings** restores the first submission’s choices.

Drag the thumbnail to another app, double-click it for Quick Look or open the result menu to share, rename or save a separate copy. Save As and Rename require an unused name. Dismiss and Clear All keep files. The last dismissed item can be restored during this session.

| With the panel focused | Action |
| --- | --- |
| ⌘O / ⌘, / ⌘W | Choose images / Settings / hide |
| ← → / ↑ ↓ | Change the visible action / select a result |
| Space / ⌘C / ⌘R | Quick Look / copy file / reveal in Finder |
| Return / ⇧⌘S | Rename selected result / save a copy |
| ⌘E / ⇧⌘R / ⌘. | Edit / retry from original / cancel that job |
| Delete / ⌘Z | Dismiss / restore last result |
| Escape | Close preview, clear selection or hide the panel |

#### File handling

**Settings → File Handling** chooses siblings, an existing local folder or app-owned temporary exports. Use **Save to** in the panel for a one-off destination. Leave the template empty for `photo.plims.webp`, or use `{name}-optimized.{ext}`, `{name}-{width}x{height}.{ext}` or `{year}/{month}/{name}.{ext}`. Width and height describe the output. Year and month use UTC at submission. A custom name must end in `.{ext}` and can include up to three relative subfolders. Collisions add a numeric suffix. Previews never reserve a filename.

Temporary exports live in the user cache under `org.plims.Plims/Exports`. Use **Save As** for a permanent copy. **Clear Temporary Exports…** checks ownership and keeps edited files, active cards, the restorable card, current drags and clipboard references. Clipboard monitoring is off. Optional copy after a drop checks the clipboard revision before writing. Plims keeps its staging journal in `~/Library/Application Support/Plims/Stages`.

### Image settings

| Action | Accepted images | Result |
| --- | --- | --- |
| Web ready | PNG, JPEG | Lossless WebP within 1920 × 1920, saved beside the source by default. |
| Optimize | PNG, JPEG, WebP | Keep the format and dimensions. Re-encode PNG and WebP losslessly or JPEG at quality 82. Skip a larger result. |
| Convert | PNG, JPEG, WebP | Export PNG, JPEG or WebP at the original display dimensions. |
| Resize | PNG, JPEG, WebP | Export to the chosen format. Limit the long edge, width, height, bounding box or percentage (1–100). Preserve proportions and never enlarge. Choose Center crop for exact output pixels within the oriented source. |

Convert and Resize offer **Balanced** (82), **Strong** (60) and **Custom** (1–100) for JPEG and WebP. WebP also offers **Lossless**. PNG always uses lossless compression. To convert a transparent image to JPEG, choose a white or black background explicitly. The default rejects that item without creating a file.

All exports strip EXIF, including GPS, and apply orientation once. Supported RGB ICC profiles travel with the image. Use [Results](#results) to try another setting.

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

The Mac script generates UniFFI bindings from the Rust dylib and builds Debug and Release products under `target/macos`. It signs the local app ad hoc, exercises the menu, panel, preferences, naming, cache protection, card actions and job bridge, and checks every Mach-O for a single arm64 slice and a macOS 14.0 deployment target, then compares CLI and Swift results. A separate Swift check decodes the exported WebPs with ImageIO to verify their geometry, orientation and transparency. Run `./scripts/test-macos.sh` for the standalone Swift lifecycle, shortcut and architecture tests. Automated placement and file handoff tests are separate from live Finder drag and multi-display checks.

```sh
target/macos/release/Plims.app/Contents/MacOS/Plims specs/fixtures/portrait.png
target/macos/release/plims inspect specs/fixtures/corrupt.png --json
```

Passing an image path to the app executable runs the original terminal probe. Expect a 2 × 3 PNG from the first command and `{"error":"corrupt_media"}` with exit 3 from the second. CLI syntax errors exit 2. Diagnostics go to stderr. See the [synthetic cases](specs/fixtures/README.md) for all expected properties.

### Windows 11 x64

The existing console probe is experimental. Its native checks belong to the deferred Windows track. To verify it later, use native x64 PowerShell 7, MSVC C++ build tools, the Windows SDK and rustup with host `x86_64-pc-windows-msvc`. From the repository root run `./scripts/check-windows.ps1`. It builds the direct Rust console probe with the `native-host` feature, checks the host and PE architecture, runs the shared suite and compares success and failure with the CLI. Native Windows results remain pending.

### Engine limits and file handling

- An engine defaults to two workers and 64 waiting items. Configuration allows 1–16 workers and 0–4096 waiting items. An over-capacity submission fails before any item starts.
- Each worker permits 32 MiB of input, 24 million pixels, 256 MiB of image memory and a 64 MiB staging file by default. Image accounting includes encoded input, live pixel buffers, a 16 MiB codec allowance and conservative estimates for JPEG coefficients and WebP encoding. A large image can reach the memory limit before the pixel limit. Individual decoded rows are limited to 2 MiB. Process overhead is separate.
- A 30-second cooperative deadline applies per attempt. Only timeouts retry, once by default. Cancellation and deadlines are checked between file chunks, rows and phases. Blocking system calls and individual codec calls can overrun the deadline. The worker checks cancellation again before publication.
- Catalogs use schema 1 with a 1 MiB read limit and at most 64 expanded actions including references. Jobs freeze the effective plan on submission.
- The engine stages on the destination volume, verifies decoded samples and makes a hard link with exclusive creation. It tries up to 100 names. Filesystems without hard links return a write error. Pass an existing private state directory for ownership records. On Unix, call `plims_core::output::recover` with that directory at startup. Other platforms retain uncertain abandoned files.

### Codec selection

The Rust adapters run locally and accept no shell arguments or network protocols. Animated input is unsupported. Inspect the resolved build with `cargo tree -p plims-media --locked -e features`.

- `png` 0.18.1 reads still PNGs, including Adam7, and writes lossless PNGs. Its optional features are disabled. The DEFLATE path uses fdeflate, flate2 and miniz_oxide.
- `zune-jpeg` 0.5.17 reads JPEG scanlines in strict mode with the default CPU features, including NEON on Apple Silicon. The engine checks dimensions and memory before decoding pixels.
- `image` 0.25.10 provides EXIF orientation parsing and JPEG encoding. The locked `image-webp` 0.2.5 adapter reads still WebP and writes both lossy and lossless WebP. The lossy path replicates edge pixels to complete VP8 blocks and keeps the original display bounds and alpha plane.
- `plims inspect` accepts all three still formats. The `web-ready` preset keeps its revision 1 input contract of PNG and JPEG. The new manual actions are available from the Mac panel.

Every export is decoded before publication. Lossless output must match the transformed samples exactly. Lossy verification compares geometry, color profile and exact alpha, then limits mean absolute 8-bit luma error over visible pixels to `78 − floor(2 × quality / 3)`. The [fixture suite](specs/fixtures/README.md) also checks color samples and geometry with independent decoders.

The current adapters carry RGB ICC profiles up to 1 MiB without color conversion. Manual exports accept 16-bit PNG only for unscaled PNG output. Unsupported color descriptions, JPEG gain maps, multi-picture JPEG and animated inputs fail closed. HEIC/HEIF, AVIF, GIF, TIFF, BMP and JPEG XL have no integrated, verified reader or writer in this build. The [format matrix](openspec/roadmap.md#image-format-matrix) lists targets for later work.

Plims uses [GPLv3](LICENSE). The image codecs offer MIT licensing. Before bundling, retain the applicable copyright and license notices, review all locked dependency notices and supply the corresponding source for the distributed GPL build. The native products are development builds.
