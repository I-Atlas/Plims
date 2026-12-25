# Shared synthetic fixtures

Copy each input into a fresh temporary directory. Inspection must leave the directory unchanged. The PNG round trips use the in-memory `copy` preset, revision 1. Web ready uses the built-in `web-ready` preset, revision 1. Manual actions use a separate `image-export` plan, revision 1. All source and competitor bytes must survive each case.

| Case and input | Operation | Expected properties and allowed changes |
| --- | --- | --- |
| `corners.png` | Inspect twice and losslessly re-encode twice | 94 bytes, 3 × 2, transparent. Each decoded RGBA8 sample matches `corners.rgba`. Both encoded copies match byte for byte. |
| `portrait.png` | Inspect and export | 95 bytes, 2 × 3, transparent. Same ordered samples with different row boundaries. Only the new verified PNG may remain. |
| `tiny.png` | Optimize and explicitly export | 70 bytes, 1 × 1, opaque red. Skip the larger optimization. Keep one explicit copy and report its increase. |
| `corrupt.png` | Inspect a PNG signature without chunks | `corrupt_media`, no output. |
| `oversize.png` | Inspect a 100000 × 100000 header | `pixel_limit` before pixel allocation. No output. |
| `landscape.png` | Run Web ready with the default destination | The 3000 × 1500 transparent PNG produces a 1920 × 960 sibling named `landscape.plims.webp`. |
| `upright.png` and `small.png` | Run Web ready as one batch into an empty `out/` directory | The 1500 × 3000 portrait produces `out/upright.plims.webp` at 960 × 1920. The 640 × 480 image produces `out/small.plims.webp` at 640 × 480. |
| `rotated.jpg` | Inspect JPEG bytes under a PNG filename and export the JPEG with Web ready | The 1500 × 3000 grid with EXIF orientation 6 displays at 3000 × 1500. The 1920 × 960 `out/rotated.plims.webp` has blue and red above yellow and green, all opaque. |
| `north/фото.png` and `south/фото.png` | Copy the two transparent fixtures to these paths and export concurrently | Two distinct new names with their respective dimensions. An existing `фото.plims.png` stays intact. |
| Adverse conditions | Use temporary directories, phase barriers, denied writes, staged file replacement, timeouts and cancellation | No uncommitted output. Independent work continues. Preserve a replacement and any committed output. Remove only an owned, inactive partial on recovery. |

The tiny RGBA8 reference lists opaque red, clear black, green with alpha 128, opaque blue, white with alpha 64 and opaque yellow in reading order. The JPEG contains red and green above blue and yellow before rotation.

The three larger PNGs share a pattern. In reading order the quadrants are opaque red, green with alpha 128, blue with alpha 64 and opaque yellow. The central rectangle from 40% to 60% along both axes is fully transparent. The [Web ready tests](../../crates/plims-core/tests/web_ready.rs) decode the published WebPs to check the corners and sample alpha inside and outside that rectangle.

## Selectable image exports

Use the [engine scenarios](../../crates/plims-core/tests/image_exports.rs) and [codec tests](../../crates/plims-media/tests/export.rs) with the same disposable copies. Run `./scripts/check-macos.sh` for the Swift and ImageIO checks.

| Input | Settings | Expected result |
| --- | --- | --- |
| `rotated.jpg` | WebP quality 80, original size and 1200 px long edge | 3000 × 1500 and 1200 × 600. Sampled quadrants match the upright JPEG within 24 levels per RGB channel. No second rotation or retained EXIF. |
| `small.png` | JPEG with no background, then white and black | The first attempt returns `background_required` without publishing. At quality 85 the central pixel is within three levels per channel of the chosen background. |
| `small.png` copied as `actual PNG.jpg` | 319 px long edge, WebP quality 80 | Both desktop routes save distinct 319 × 239 files with alpha in the selected directory. Changing the panel after the drop leaves that request intact. |
| `corners.png` | WebP lossless with a 1200 px bound | The 3 × 2 samples still match `corners.rgba`, including transparent RGB. |
| Generated 48 MP header, RGB ICC, 16-bit and animated cases | Test each adapter under its decode budget | Reject the oversized header before allocating pixels. Retain supported profiles, avoid silent precision loss and reject animation. |

## macOS image batches

Run the [routing and workflow checks](../../apps/macos/Tests/BatchModelTests.swift) and [queue cases](../../apps/macos/Tests/BatchRunnerTests.swift) with `./scripts/check-macos.sh`. For interactive checks use disposable copies of the same files.

| Input | Operation | Expected result |
| --- | --- | --- |
| 5, 6, 30 and 31 copies of `corners.png` under distinct names | Drop or choose each group with default thresholds | Full, Compact, Compact, then one Batch window awaiting review. Even a small folder opens Batch. |
| Two nested folders containing `same.png`, a link cycle, a previous export and a damaged image | Stop discovery, rescan, filter, remove one row and apply a selected override. Run Web ready with and without preserved subfolders. | Keep scanned rows on stop. Label links and duplicates. Exclude generated outputs. Preserve subfolders or assign unique suffixes. Retry the failed row independently. |
| 100 mixed rows, then 20 directories of 50 copies of `corners.png` with repeated basenames | Use a Web ready preset, pause, edit settings outside the submission, run a separate job, resume, scroll and cancel after a commit. Repeat to completion. | One outcome per accepted row. Stable indices, frozen settings, unchanged originals, distinct output paths and no partials. Direct over-capacity requests still fail. |
| A stalled worker and an injected disk-full write in the [engine tests](../../crates/plims-core/src/jobs/tests.rs) | Run `cargo test --locked -p plims-core stalled_write`. On a disposable constrained volume, also test real slow writes and insufficient space. | The healthy worker can finish. A full destination reports `storage_full` and keeps existing files. Retry with a writable destination. |

## macOS video and mixed batches

[VideoFixtures.swift](../../apps/macos/Tests/VideoFixtures.swift) copies the [synthetic clips](video/) into a fresh directory, creates a truncated input and verifies the intact sources with AVAssetReader. Each clip shows red and green above blue and yellow in encoded coordinates, with a white square moving to the right. Check the displayed orientation, frame timestamps and tracks after reopening each export. Preserve the originals and keep only verified outputs.

| Input | Operation | Expected result |
| --- | --- | --- |
| `mixed/silent.mp4` | Export to H.264 with original dimensions | 320 × 180, Rec. 709, 60 frames over two seconds at 30 fps. No audio track. |
| `mixed/rotated.mov` | Export with original timing and audio, then explicitly remove audio | 320 × 180 encoded, displayed at 180 × 320 after one clockwise quarter turn. The first three frames begin at 0, 1/60 and 4/60 seconds. Keep the two-second, 48 kHz mono AAC tone in sync with all 60 frames. Only the muted export loses the track. |
| `hdr.mov` | Request an SDR export without tone mapping | Reject the HEVC Main 10 source tagged with Rec. 2020 and PQ. This clip tests tag detection only. |
| `long.mp4` | Cancel a running encode | 640 × 360, 300 frames over ten seconds. Stop without publishing a partial. Existing exports remain usable. |
| `mixed/` and `corrupt.mp4` | Add the folder and the damaged file to Batch. Select separate image and video conversions. | The two clips and `small.png` use their respective settings. The truncated first 40 bytes of `silent.mp4` fail independently. |

To prepare a manual test set from the repository root, use a fresh destination.

```sh
work=$(mktemp -d)
xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macosx14.0 -D GENERATE_VIDEO_FIXTURES \
    apps/macos/Tests/VideoFixtures.swift -o "$work/fixtures"
"$work/fixtures" "$work/inputs"
```

## Size targets, comparison and adaptive quality

Use the [image export tests](../../crates/plims-core/tests/image_exports.rs) and [adaptive cases](../../crates/plims-core/src/images/adaptive.rs) with `cargo test --locked -p plims-core`. Run `./scripts/check-macos.sh` for the [Mac fit controls](../../apps/macos/Tests/FitTests.swift), [comparison window](../../apps/macos/Tests/CompareTests.swift) and [video search](../../apps/macos/Tests/VideoHelperTests.swift). Use a Mac with VideoToolbox access for the live movie export.

| Input | Operation | Expected result |
| --- | --- | --- |
| `small.png` | Convert to Adaptive WebP with a 200 KB limit. Repeat with the exact lossless byte count, then one byte less with explicit Lossless and resizing off. | The first two exports preserve all 640 × 480 RGBA samples. The last reports `target_unreachable`. Earlier files stay intact. |
| Generated 512 × 512 noise with a translucent strip | Compare quality 100 without a limit, then Lossless, manual and Adaptive WebP at 200,000 bytes. Keep resizing off. | The unlimited export exceeds the target. Lossless cannot fit. Both lossy requests fit with every alpha value unchanged. |
| Generated gradients, two-color graphics, glyphs, UI and partial transparency | Choose Adaptive WebP without a size limit. | Photo quality starts at 82. The four graphics cases retain exact pixels, with an explanation for each choice. |
| `small.png` and `rotated.jpg` | Select a result and press ⌘K. Drag the divider, zoom and pan. Change quality rapidly and try Reset, then Export Copy. | Both sides follow the same viewport. A checkerboard shows transparency. Only the newest render can replace the preview. Rendering and resetting leave the directory unchanged. Export Copy writes a verified sibling from the source. |
| A saved image | Press ⌘F. Compare 200 KB and 200 KiB, then enter 0.001 KiB and export. | The displayed limits are 200,000, 204,800 and 1 byte. The last request fails without a new file or loss of the previous result. |
| `video/rotated.mov` | Export MP4/H.264 at 10 MB with AAC retained. Press ⌘K and seek, pause and replay. Repeat at 10 KB. | The complete MP4 is at most 10,000,000 bytes with the original display orientation, timestamps and audio duration. Both views share one muted timeline. The AAC track alone exceeds the smaller limit. No oversized output remains. |
| A synthetic silent MOV larger than 10 MB, with 450 moving color-grid frames at 1920 × 1080 and 30 fps | Export MP4/H.264 at quality 75 with a 10 MB limit, original size and timing, and further resizing disabled. | Reopen the result and verify at most 10,000,000 bytes, 450 frames, 15 seconds, unchanged presentation timestamps and no audio track. Compare the source bytes with the untouched test copy. |

## Regeneration

The checked-in bytes are sufficient for both platforms. To regenerate from the repository root, use Node 24 for the PNG fixtures and macOS ImageIO for the JPEG.

```sh
node specs/fixtures/generate.mjs
xcrun swift specs/fixtures/generate-rotated.swift
```

Compare JPEG properties across system encoders. Exact encoded bytes are required for the pinned lossless PNG checks.

The video files are already included for tests. To regenerate them in a temporary directory, run the following in Bash with FFmpeg 9, libx264 and libx265. Keep `silent.mp4`, `long.mp4`, `rotated.mov` and `hdr.mov` after verifying their properties. The unrotated `vfr.mov` is an intermediate.

```bash
(
set -eu
out=$(mktemp -d)
echo "Writing video fixtures to $out"
video() {
    local w=$1 h=$2 seconds=$3
    shift 3
    ffmpeg -v error -nostdin -f lavfi -i "
        color=0xE4484E:s=${w}x${h}:r=30:d=$seconds,
        drawbox=w=iw/2:h=ih/2:x=iw/2:color=0x1E967C:t=fill,
        drawbox=w=iw/2:h=ih/2:y=ih/2:color=0x2458BB:t=fill,
        drawbox=w=iw/2:h=ih/2:x=iw/2:y=ih/2:color=0xFFC847:t=fill[bg];
        color=white:s=32x32:r=30:d=$seconds[marker];
        [bg][marker]overlay=x='mod(t*140,main_w-32)':y='main_h/3-16'" "$@"
}
sdr=(-c:v libx264 -threads:v 1 -bf 0 -x264-params colorprim=bt709:transfer=bt709:colormatrix=bt709
     -colorspace bt709 -color_trc bt709 -color_primaries bt709 -bitexact)
video 320 180 2 "${sdr[@]}" "$out/silent.mp4"
video 640 360 10 "${sdr[@]}" "$out/long.mp4"
video 320 180 2 -f lavfi -i 'sine=frequency=440:sample_rate=48000:duration=2' \
    -vf 'settb=1/60,setpts=2*N-mod(N\,2)*lt(N\,59)' -fps_mode passthrough -enc_time_base 1:60 \
    -c:a aac -b:a 64k "${sdr[@]}" "$out/vfr.mov"
ffmpeg -v error -nostdin -display_rotation:v:0 -90 -i "$out/vfr.mov" -map 0 -c copy -bitexact "$out/rotated.mov"
video 320 180 2 -c:v libx265 -pix_fmt yuv420p10le -tag:v hvc1 \
    -x265-params 'log-level=error:pools=none:frame-threads=1:bframes=0:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc' \
    -colorspace bt2020nc -color_trc smpte2084 -color_primaries bt2020 -bitexact "$out/hdr.mov"
)
```

## Clipboard and watched folders

Use a private pasteboard with synthetic items and a disposable preferences suite. For the watch tests, create a fresh local inbox with a nested output folder. Do not select real screenshot folders, read a personal clipboard or use a Photos library.

| Input or event | Operation | Expected outcome |
| --- | --- | --- |
| Copied `corners.png`, monitoring off | Optimize Once at width 2 in WebP, then Paste a fresh copy using Web ready | The first copy has a 2 px wide WebP and a compatible PNG. Paste creates one 3 × 2 temporary result and leaves the copy alone. After editing and dismissal, both exports survive and the staged input is gone. |
| A copied PNG, then newer text during encoding | Hold the first automatic admission and change the pasteboard revision | The newer text survives. The job releases its private files. A later eligible copy gets one conversion and a self-write never loops. |
| Photos representation of `corners.png` | Offer a single-page TIFF, then offer just a Photos asset identifier | Only the permitted TIFF produces a 3 × 2 raster. An unavailable representation leaves the clipboard unchanged. |
| Private, transient, remote, excluded, mixed or excessive items | Try reading the entire selection | No partial replacement, new output or clipboard history. |
| `video/rotated.mov` in stages | Write 12 bytes, then 60, then the whole recording | No admission for the incomplete versions. One job for the finished recording. With hardware encoding available the default export is an MP4 at display size 180 × 320. |
| Paused inbox with two PNGs | Quit, remove one pending input, relaunch and resume | Only the surviving file is accepted. An existing image, temporary files, symlinks, locked files and generated results stay unprocessed. |
| `corners.png` in a watched folder | Convert to PNG using `Exports/{name}-ready.{ext}` and enable copy-back | One job, one custom-named output under the watch, one tagged file reference and unchanged source bytes. |
| An automatic source replaced during inspection or commit | Substitute `portrait.png` for `corners.png` | Reject the previous version, preserve the replacement and leave the destination empty. |
