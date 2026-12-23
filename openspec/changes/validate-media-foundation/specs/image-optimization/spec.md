# Image optimization

## Purpose

Define the first image workflow so a caller can verify geometry, orientation, transparency and the actual exported file.

## ADDED Requirements

### Requirement: I01 Inspect PNG and JPEG

Plims SHALL inspect PNG and JPEG data and report media type, byte count, transparency and display dimensions after accounting for EXIF orientation. It MUST surface [input failures](../../../../specs/file-safety/spec.md) before transformation.

#### Scenario: Portrait pixels with a rotation tag

- **WHEN** a JPEG with a 1500 × 3000 pixel grid and a 90-degree orientation is inspected
- **THEN** the report identifies JPEG and a 3000 × 1500 display image with the measured source byte count

#### Scenario: Truncated PNG

- **WHEN** a PNG signature is followed by truncated image data
- **THEN** the item reports a typed media failure and no conversion succeeds for it

### Requirement: I01 Web ready geometry and alpha

The `web-ready` preset displayed as **Web ready** SHALL apply orientation once, use resize-to-fit within 1920 × 1920 while preserving aspect ratio without upscaling and explicitly convert to lossless WebP. The encoder MUST preserve the resulting 8-bit RGBA samples after resizing. The operation MUST preserve transparency and export separate outputs under [F01](../../../../specs/file-safety/spec.md).

#### Scenario: Transparent landscape with known corners

- **WHEN** a transparent PNG measuring 3000 × 1500 after orientation runs through Web ready
- **THEN** the decoded WebP measures 1920 × 960 and retains the expected corner arrangement and alpha pattern

#### Scenario: Portrait and small inputs

- **WHEN** an upright 1500 × 3000 image and a 640 × 480 image run together
- **THEN** the outputs measure 960 × 1920 and 640 × 480 respectively

#### Scenario: Rotated JPEG export

- **WHEN** the tagged JPEG from inspection is converted
- **THEN** decoding shows a 1920 × 960 landscape with colored corners in the correct visual positions and no second rotation

### Requirement: I01 Verify the encoded image

Plims SHALL decode the candidate WebP and check readability, type, requested geometry and every resulting RGBA sample, including alpha, before allowing publication.

#### Scenario: The encoder returns success with a broken result

- **WHEN** the candidate cannot be decoded, has the wrong geometry or changes a required RGBA sample
- **THEN** verification fails the item and no completed output appears
