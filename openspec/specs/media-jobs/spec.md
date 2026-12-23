# Media jobs

## Purpose

Define what a caller can observe from submission through cleanup, including partial success and equivalent results across interfaces.

## Requirements

### Requirement: J01 Job identity and item lifecycle

The engine SHALL bind a stable job ID to the origin, ordered input references, [resolved recipe revision](../recipes/spec.md), output policy and resource limits. Each item SHALL advance through queued, inspecting, processing, verifying and committing as applicable, ending exactly once as succeeded, skipped, failed or cancelled. A batch SHALL allow partial success.

#### Scenario: An item fails before processing

- **WHEN** a caller submits a valid image, a corrupt image and another valid image together
- **THEN** the two valid items can reach committing and succeed independently
- **AND** the corrupt item fails during inspection without a commit
- **AND** all three outcomes remain associated with their original positions and the same job ID

#### Scenario: Completions arrive out of order

- **WHEN** the last item finishes first and its completion notification is delivered twice
- **THEN** the caller sees one terminal outcome for that input and the original submission order is preserved

### Requirement: J01 Progress and result fields

Plims SHALL expose the current phase and honest progress, using indeterminate progress for unknown totals. Each item result SHALL include its source reference, outcome, output reference if any, media type, dimensions or duration, input and output byte counts, warnings and typed error as applicable. Unknown properties MUST remain distinguishable from measured zeroes.

#### Scenario: Processing starts before the total is known

- **WHEN** an encoder reports work without a known total
- **THEN** progress identifies the phase without inventing a percentage

#### Scenario: Inspect a partial batch report

- **WHEN** one conversion grows and a second input cannot be decoded
- **THEN** the first result identifies the output, measured sizes, media properties and increase warning
- **AND** the second identifies the source and typed failure without claiming an output

### Requirement: J02 Bounded work

The engine SHALL enforce finite limits on parallelism, decoded pixels, memory, temporary storage, queue length, codec runtime and retry count. It MUST stop work that cannot stay within the applicable limits and identify the exhausted resource.

#### Scenario: Demand exceeds capacity

- **WHEN** all worker slots and queue positions are occupied and another request arrives
- **THEN** no extra worker starts and the caller receives a capacity error

#### Scenario: A codec exceeds its budget

- **WHEN** a codec times out repeatedly or a decode would exceed the pixel, memory or storage budget
- **THEN** the engine stops within the configured attempt and time limits and reports the constraint
- **AND** the failed item publishes no output

### Requirement: J02 Cancellation and teardown

Plims SHALL cancel queued and active work for the requested job only, reap subprocesses, release handles and remove only its own partial files. A successful [commit](../file-safety/spec.md) SHALL prevail over concurrent cancellation.

#### Scenario: Cancel a mixed queue

- **WHEN** job A has a running worker and a queued item while B runs independently and the caller cancels A
- **THEN** the queued item never starts and the active uncommitted item ends cancelled
- **AND** A leaves no live worker, open handle or owned partial and B continues unaffected

#### Scenario: Publication wins a cancellation race

- **WHEN** publication succeeds just before cancellation reaches the worker
- **THEN** the committed file remains available and its result reports success and the actual destination

### Requirement: R02 Equivalent operations across interfaces

The same effective request through a dropzone, shortcut, watched folder, CLI or MCP SHALL agree on dimensions, media type, alpha policy, size constraints and error semantics. Plims SHALL expose unsupported features through capability discovery and actionable errors. Byte equality is required only for preserved originals and deterministic lossless cases.

#### Scenario: Compare a preset across routes

- **WHEN** each available route runs the same frozen preset on the same fixtures, including an invalid input
- **THEN** dimensions, type, alpha samples, size decisions and typed failures agree
- **AND** different hardware encoders can produce different bytes while meeting these checks

#### Scenario: Requested encoder is missing

- **WHEN** a caller queries capabilities and requests an unavailable output type
- **THEN** discovery identifies the missing support and the request explains how to recover without silently substituting another format
