## ADDED Requirements

### Requirement: ZIP And 7z Compression
The system SHALL allow users to compress one or more files or folders into a single archive using `ZIP` or `7z` format, with configurable output directory and archive filename.

#### Scenario: Compress selected inputs to target location
- **WHEN** the user selects one or more files/folders, chooses `ZIP` or `7z`, and confirms output path and name
- **THEN** the system produces an archive at the configured location
- **AND** the output archive can be opened by common tools for the selected format

### Requirement: ZIP And 7z Extraction With Conflict Policy
The system SHALL extract `ZIP` and `7z` archives into a target directory and SHALL support conflict policies `skip`, `overwrite`, and `rename`.

#### Scenario: Extract archive with overwrite policy
- **WHEN** the user extracts an archive into a directory containing same-name files and selects `overwrite`
- **THEN** the system replaces existing conflicting files and keeps non-conflicting files unchanged

#### Scenario: Extract archive with rename policy
- **WHEN** the user extracts an archive into a directory containing same-name files and selects `rename`
- **THEN** the system keeps existing files and writes extracted conflicts with generated unique names

### Requirement: Volume Compression
The system SHALL support split archive creation with preset sizes `100MB`, `500MB`, `1GB`, and custom size input with minimum `1MB`.

#### Scenario: Create split archive with preset size
- **WHEN** the user selects split compression with preset `500MB`
- **THEN** the system generates a sequence of volume files in deterministic order
- **AND** the volume set can be used for single-pass reconstruction by supported extraction tools

#### Scenario: Reject invalid custom split size
- **WHEN** the user enters custom split size smaller than `1MB`
- **THEN** the system blocks task start and shows a validation error

### Requirement: Volume Extraction With Missing-Volume Protection
The system SHALL support selecting any single volume to start extraction, auto-discover sibling volumes in the same directory, and abort extraction when any required volume is missing.

#### Scenario: Extract by selecting a middle volume
- **WHEN** the user selects one volume file from a complete volume set
- **THEN** the system auto-detects all required volumes and completes extraction

#### Scenario: Missing volume aborts extraction without dirty output
- **WHEN** one or more required volumes are missing
- **THEN** the system aborts extraction
- **AND** the system reports missing volume filename(s)
- **AND** the system does not leave partial extracted payload as completed output

### Requirement: Password-Protected Archive Operations
The system SHALL support password-protected compression and password-required extraction for `ZIP` and `7z` workflows.

#### Scenario: Compress with password confirmation
- **WHEN** the user enters and confirms a password for compression
- **THEN** the system produces an encrypted archive requiring password on extraction

#### Scenario: Wrong password cannot produce valid extraction
- **WHEN** the user provides an incorrect password for encrypted archive extraction
- **THEN** extraction fails with password error
- **AND** no valid extracted content is produced

### Requirement: Archive Error Code Contract
The system SHALL normalize archive operation failures into stable error codes: `E1001` (wrong password), `E1002` (missing volume), `E1003` (corrupted archive), `E1004` (insufficient permissions), `E1005` (output not writable), `E1006` (file in use), `E1007` (insufficient disk space), and `E1008` (engine execution failure).

#### Scenario: Engine exits with mapped error
- **WHEN** the underlying archive engine returns a known failure condition
- **THEN** the system emits the corresponding normalized error code for UI and logs

#### Scenario: Engine exits with unknown error
- **WHEN** the underlying archive engine fails without a recognized mapping
- **THEN** the system emits `E1008` with original engine exit details in task logs
