# Validate the media foundation

## 1. M0 workspace

- [x] 1.1 Create the Rust workspace with a pinned stable toolchain, initial core and minimal `plims` CLI, platform-gated dependencies and a committed `Cargo.lock`. Verify `cargo build --workspace --locked` and `cargo run --locked --bin plims -- --help` from a clean checkout. Document prerequisites and build commands in the [README](../../../README.md#apple-silicon). (B01)
- [x] 1.2 Add the first workspace test and [fixture set](../../README.md#fixtures) or deterministic generators with expected properties. Verify `cargo test --workspace --locked` reads the same data twice without changing sources. (B03)
- [x] 1.3 Add a local media probe and connect the CLI. Verify an actual PNG reports measured dimensions and a corrupt file produces a typed failure. Document [codec build options, supported directions and redistribution constraints](../../../README.md#codec-selection). (B01, F02)

## 2. M0 shared engine

- [x] 2.1 Implement typed actions, pipeline validation, safe versioned catalog reads, atomic writes and submission snapshots. Verify a queued item keeps its revision after an edit. (R01)
- [x] 2.2 Implement ordered job identities, item transitions, progress, typed results and capability discovery. Verify a mixed batch reports one outcome per input and an unavailable backend explains recovery. (J01, R02)
- [x] 2.3 Implement and document bounded queues, worker and decode budgets, timeouts, retries and cancellation. Verify a queued cancellation starts no worker and a running cancellation releases its handles. (J02)
- [x] 2.4 Implement local input checks, typed backend arguments, restricted protocols and redacted logging. Verify a URL, external playlist, raw flag and oversize header fail without a fetch, shell or sensitive diagnostic. (F02)
- [x] 2.5 Implement destination selection, same-volume staging, verification, exclusive commit and ownership-aware recovery. Verify duplicate basenames stay distinct and no existing file changes. (F01, F02)
- [x] 2.6 Automate recipe and lifecycle tests for unknown actions, cycles, incompatible types, interrupted writes, frozen revisions, unknown totals, out-of-order results and parity. Verify expected states and errors with `cargo test --workspace --locked`. (J01, R01, R02)
- [x] 2.7 Automate each budget boundary, timeout and retry exhaustion, cancel before and after commit and a concurrent unaffected job. Verify no leaked worker, handle or owned partial and no lost committed result. (J02)
- [x] 2.8 Automate probe and path failures, larger optimization versus conversion, in-place rejection, concurrent claims, disk or permission failures, log privacy and safe restart cleanup. Verify originals and competitors bytewise and run a known-good lossless round trip. (B03, F01, F02)

## 3. M0 host integration

- [x] 3.1 Generate the narrow UniFFI bindings and connect the Swift 6 host. Verify a probe returns real dimensions through the boundary without transporting full media buffers. (B01)
- [x] 3.2 Add and document the Mac check script for both configurations. Verify `uname -m`, `ARCHS = arm64`, Rust target, deployment target and `lipo -archs` for every Mach-O. Exercise a negative architecture case. (B02)
- [x] 3.5 Automate Swift bridge checks. Verify valid dimensions and corrupt-input errors match the engine fixtures, progress callbacks stop on teardown and the UI receives no late updates. (B01, B03)

## 4. M0 native checks

- [x] 4.1 On a clean Apple Silicon checkout run the [three locked workspace checks](../../roadmap.md#m0) and [Mac script](../../../scripts/check-macos.sh). Verify pinned tools, arm64-only Debug and Release binaries, fixture dimensions, typed failure and unchanged lockfile. (B01–B03)

## 5. M1 images

- [x] 5.1 Implement PNG and JPEG inspection, EXIF orientation, proportional fit without upscaling and explicit WebP export in `web-ready`. Verify the resolved operations specify 1920 × 1920 bounds and preserve alpha. (I01)
- [x] 5.2 Decode candidates before commit. Verify an unreadable or incorrectly sized candidate fails without publication. (I01, F01)
- [x] 5.3 Automate the [image scenarios](specs/image-optimization/spec.md). Verify a 3000 × 1500 transparent fixture yields 1920 × 960 WebP with the expected alpha pattern, corners, rotated JPEG geometry and unchanged small-image dimensions. (I01)

## 6. M1 desktop adapters

- [x] 6.1 Implement menu bar, configurable shortcut, chooser and floating NSPanel with AppKit drag destinations. Verify placement respects the pointer display, reveal requests no activation and chooser fallback survives a shortcut conflict. (D01)
- [x] 6.3 Check the existing macOS cards against [D02](specs/native-dropzone/spec.md#requirement-d02-live-result-cards) and close any gaps. Run `./scripts/check-macos.sh` with thumbnail, filename, progress, exact sizes, savings or increase, actual destination and terminal state coverage. Verify Cancel, Reveal, Copy Result and that dismissing a card preserves its file. (D02)
- [x] 6.4 Automate placement, fallback, cancellation, stale callbacks, colliding output paths and hidden rendering checks. Verify no duplicate submission, wrong revealed file or continuous hidden redraw. Keep live drags separate. (D01, D02)

## 7. M1 command line

- [x] 7.1 Implement the [M1 CLI examples](../../roadmap.md#command-examples), wait behavior, JSON output, stderr diagnostics and Ctrl+C. Document the five stable exit-code classes and verify one invocation of each. (A01)

## 8. M1 native checks

- [ ] 8.1 Run the desktop steps of the [native checklist](design.md#native-test-checklist) on Apple Silicon with Finder. Verify focus during a held drag, mixed-DPI placement, shortcut conflict handling, chooser, keyboard use, cards, cancellation, resource use and unchanged originals. (D01, D02)
- [x] 8.3 Quit the Mac app and run both [CLI examples](../../roadmap.md#command-examples) on copies of the shared fixtures. Verify the JSON, stderr and [exit codes](../../../README.md#web-ready) for success, bad preset, corrupt input, partial failure and interruption. Confirm concurrent destinations remain distinct. (A01, F01)
- [ ] 8.5 Compare the Finder, chooser and CLI runs against the [M1 exit criteria](../../roadmap.md#m1). Verify the same preset revision, dimensions, orientation, transparency, size policy and errors. Check unique destinations, byte-preserved originals and cleanup after cancellation. (B03, R02)
