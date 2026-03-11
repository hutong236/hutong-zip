## ADDED Requirements

### Requirement: Default-On Windows Metadata Sanitization
The system SHALL enable Windows compatibility sanitization by default during archive creation and SHALL exclude macOS metadata entries `__MACOSX/`, `.DS_Store`, and `._*`.

#### Scenario: Create archive with sanitization enabled by default
- **WHEN** the user starts compression without changing sanitization settings
- **THEN** the generated archive excludes `__MACOSX/`, `.DS_Store`, and `._*` entries

#### Scenario: Verify sanitized archive on Windows tools
- **WHEN** the default-sanitized archive is extracted on Windows 10/11 Explorer or 7-Zip
- **THEN** extracted content does not include `__MACOSX/`, `.DS_Store`, or `._*` artifacts

### Requirement: User-Controlled Sanitization Toggle
The system SHALL allow users to disable sanitization and SHALL apply the toggle value to new archive tasks.

#### Scenario: Disable sanitization for compatibility edge case
- **WHEN** the user disables sanitization in settings and starts a new compression task
- **THEN** the system runs compression without metadata exclusion filters

#### Scenario: Re-enable sanitization
- **WHEN** the user re-enables sanitization
- **THEN** subsequent compression tasks again exclude configured metadata entries
