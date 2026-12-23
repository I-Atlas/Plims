# Native dropzone

## Purpose

Let a user submit local files without losing a desktop drag, then inspect, cancel or use each result.

## ADDED Requirements

### Requirement: D01 Reachable desktop entry

Plims SHALL offer a macOS menu bar entry, a configurable global shortcut, a file chooser and a dropzone near the pointer. The dropzone MUST stay inside the current display's work area at mixed DPI. Failed shortcut registration MUST leave a pinned target or chooser available.

#### Scenario: Change displays and scale

- **WHEN** a user opens the dropzone by menu and then by a remapped shortcut at opposite edges of displays with different scale factors
- **THEN** the entire target remains inside the pointer display's usable area without crossing the menu bar or Dock

#### Scenario: Another app owns the shortcut

- **WHEN** the chosen key combination cannot be registered
- **THEN** Plims exposes the conflict and the user can still choose a file and run Web ready from the menu

### Requirement: D01 Preserve an external drag

Plims SHALL reveal the dropzone during a held external file drag without taking focus from the source. It MUST accept that same drag using AppKit drag destinations on macOS.

#### Scenario: Finder drop without releasing early

- **WHEN** a user starts dragging three PNGs in Finder, reveals Plims while holding the pointer and releases over Web ready
- **THEN** Finder keeps focus through reveal and all three inputs land once without restarting the drag

#### Scenario: Abandon a held drag

- **WHEN** the source cancels the drag before any drop
- **THEN** no job starts and no output is created

### Requirement: D02 Live result cards

Plims SHALL show a compact card with thumbnail when available, filename, progress, original and final byte counts, savings or increase, destination and unambiguous outcome. Hidden UI MUST remain idle without continuous rendering.

#### Scenario: Mixed results

- **WHEN** one conversion succeeds, another fails and a third is cancelled
- **THEN** the completed card shows the actual file, sizes and byte change and the other cards identify failure and cancellation separately
- **AND** neither unfinished item offers a nonexistent result

#### Scenario: Hide the interface

- **WHEN** the panel is hidden and no work or user input remains
- **THEN** continuous redraws stop and reopening restores the available results

### Requirement: D02 Result actions and dismissal

A user SHALL be able to Cancel pending work and Reveal or Copy Result for a committed output. Dismissing a card MUST leave completed files intact.

#### Scenario: Act on a colliding output

- **WHEN** the user reveals and copies a result that received a unique name and then dismisses its card
- **THEN** the file manager and clipboard identify the actual output and both that output and its source remain intact

#### Scenario: Cancel from a card

- **WHEN** the user selects Cancel while another independent job runs
- **THEN** the card reflects the actual [J02 outcome](../../../../specs/media-jobs/spec.md#requirement-j02-cancellation-and-teardown) and the other job continues
