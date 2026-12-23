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

## Regeneration

The checked-in bytes are sufficient for both platforms. To regenerate from the repository root, use Node 24 for the PNG fixtures and macOS ImageIO for the JPEG.

```sh
node specs/fixtures/generate.mjs
xcrun swift specs/fixtures/generate-rotated.swift
```

Compare JPEG properties across system encoders. Exact encoded bytes are required for the pinned lossless PNG checks.
