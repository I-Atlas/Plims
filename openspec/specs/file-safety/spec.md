# File safety

## Purpose

Protect user data from input selection through publication and recovery, including simultaneous jobs in different processes.

## Requirements

### Requirement: F01 Preserve sources and select destinations

Plims SHALL leave original bytes and paths intact regardless of outcome. The initial release MUST disallow in-place replacement. A new output SHALL default to a sibling such as `photo.plims.webp` or use the explicitly selected output directory, subject to the caller's write scope.

#### Scenario: Convert a local photo

- **WHEN** a user converts `photo.png` to WebP without selecting a directory
- **THEN** a separate `photo.plims.webp` appears beside the unchanged source if that name is available and permitted

#### Scenario: Attempt to replace the input

- **WHEN** a request explicitly asks to overwrite its source or selects a destination that resolves to the source
- **THEN** Plims rejects replacement and the input retains its original path and bytes

### Requirement: F01 Publish verified outputs without replacement

Plims SHALL stage output on the destination volume, verify it before publication and reserve collision-safe names. Commit MUST atomically exclude replacement of any existing file, even across processes and for inputs sharing a basename.

#### Scenario: Another job wins the destination name

- **WHEN** another job creates the proposed output after validation but before commit
- **THEN** Plims commits under a new unique name or reports a conflict
- **AND** the original source and the competing output remain byte-for-byte unchanged

#### Scenario: Two folders contain the same name

- **WHEN** `north/photo.png` and `south/photo.png` with different content are exported to one directory
- **THEN** successful outputs have distinct names and each result points to its own input's conversion

#### Scenario: Verification or publication fails

- **WHEN** a temporary file fails decoding, the disk fills or write permission is lost
- **THEN** the item fails without exposing a partial result or changing any previous file

### Requirement: F01 Distinguish optimization from conversion

For optimization alone Plims SHALL skip a larger result and explain why. For explicit conversion it SHALL keep the requested format even if larger and disclose the increase on success.

#### Scenario: An optimization increases size

- **WHEN** an optimization would turn 900 bytes into 950 bytes
- **THEN** the item is skipped with a size explanation and no new output

#### Scenario: Conversion costs more bytes

- **WHEN** a verified explicit WebP conversion grows from 900 to 950 bytes and meets the other constraints
- **THEN** Plims publishes WebP and reports the 50-byte increase

### Requirement: F02 Validate local input and constrain backends

Plims SHALL accept only user-selected local data, probe actual media type and reject malformed, unsupported and oversized inputs safely. Backend calls MUST use typed arguments, a trusted executable or library, restricted input types and restricted protocols. Shell execution, arbitrary commands or encoder flags, remote URLs, network fetches and external playlist references are forbidden.

#### Scenario: Content contradicts a filename

- **WHEN** a file named `photo.png` contains corrupt data, an unsupported type or a header exceeding decode limits
- **THEN** inspection rejects it before unbounded allocation or encoding and returns a typed reason

#### Scenario: Indirect or executable input

- **WHEN** a request includes a URL, a playlist referring to another resource, a shell command or a raw codec option
- **THEN** no external reference is followed, no network request is made and no command or unapproved option runs

#### Scenario: Punctuation in a valid path

- **WHEN** a supported local image has spaces, Unicode and shell metacharacters in its name
- **THEN** the backend receives that path as data and processes only the selected image

### Requirement: F02 Private diagnostics and safe recovery

Default logs MUST omit sensitive paths and clipboard contents. Recovery SHALL remove abandoned temporary files only after establishing both Plims ownership and inactivity.

#### Scenario: Failure involving private data

- **WHEN** processing fails for a private path or clipboard image
- **THEN** the default diagnostic identifies the problem without exposing either the sensitive path or clipboard data

#### Scenario: Restart during another process's job

- **WHEN** recovery finds a confirmed abandoned Plims partial, a live worker's partial and an unfamiliar lookalike
- **THEN** only the confirmed abandoned partial is removed and uncertain files remain untouched
