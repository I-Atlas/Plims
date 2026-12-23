# Recipes

## Purpose

Give each entry point the same meaning for a saved operation and keep submitted work stable while the catalog changes.

## Requirements

### Requirement: R01 Typed actions and triggers

A quick action SHALL represent one typed operation. A pipeline SHALL order validated operations. A preset SHALL name a versioned pipeline. A trigger SHALL bind that preset to a drop target, shortcut or automatic source. The GUI, CLI and MCP SHALL resolve presets from a shared catalog for [interface parity](../media-jobs/spec.md#requirement-r02-equivalent-operations-across-interfaces).

#### Scenario: Invoke the same preset by name and ID

- **WHEN** a drop target, shortcut and automatic source point to the preset that a CLI or MCP caller selects by ID
- **THEN** all resolve the same revision, accepted inputs, operation order and parameters at the same catalog version

### Requirement: R01 Validate the complete sequence

Plims SHALL validate the whole pipeline before processing and reject incompatible types, conflicting parameters, cycles and unknown actions with a reason.

#### Scenario: A late step is invalid

- **WHEN** a valid resize is followed by an unknown action, a video-only step for a still image or mutually conflicting targets
- **THEN** validation identifies the conflict and no step starts or writes output

#### Scenario: References form a cycle

- **WHEN** a saved pipeline refers back to itself through another pipeline
- **THEN** resolution stops with a cycle error before any job processes media

### Requirement: R01 Freeze revisions and share catalog updates safely

Submission SHALL freeze the resolved revision, ordered actions and effective settings for all items of the job. A preset edit SHALL affect only future submissions. Catalog readers in separate processes MUST see complete versioned data through safe reads and atomic writes.

#### Scenario: Edit during a batch

- **WHEN** a user changes the size limit halfway through a batch while several items are still queued
- **THEN** every item in that batch uses the original revision and limit
- **AND** a later submission resolves the saved revision and new limit

#### Scenario: Save is interrupted

- **WHEN** the editor stops before publishing a catalog update while a headless client reads the preset
- **THEN** the client sees the last complete version and no partial step list becomes active
