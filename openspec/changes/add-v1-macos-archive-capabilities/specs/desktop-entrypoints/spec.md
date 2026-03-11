## ADDED Requirements

### Requirement: Main Window Archive Workflow
The system SHALL provide a main window workflow that supports drag-and-drop input, archive parameter configuration, progress display, task cancelation, and retry.

#### Scenario: Start compression from main window
- **WHEN** the user drags files into the main window, selects options, and starts compression
- **THEN** a task is created and live progress is displayed in the task list

#### Scenario: Recover from failed task in main window
- **WHEN** a task fails in the main window
- **THEN** the user can view error details and trigger one-click retry

### Requirement: Menu Bar Quick Actions
The system SHALL provide menu bar actions for quick compression, quick extraction, recent tasks, and opening the main window.

#### Scenario: Run quick extraction from menu bar
- **WHEN** the user selects quick extraction from menu bar and chooses an archive
- **THEN** the system starts extraction without requiring prior main-window navigation

#### Scenario: Open recent tasks from menu bar
- **WHEN** the user opens recent tasks in menu bar
- **THEN** the system displays latest task statuses and allows jumping to full task details

### Requirement: Finder Context Menu Integration
The system SHALL expose Finder context actions: `Compress to ZIP`, `Compress to 7z`, `Extract Here`, and `Extract To...`.

#### Scenario: Start compression from Finder context menu
- **WHEN** the user triggers `Compress to ZIP` or `Compress to 7z` from Finder
- **THEN** the selected items are submitted as a new task through extension-to-app communication
- **AND** the task appears in the main app task list

#### Scenario: Start extraction to selected directory from Finder context menu
- **WHEN** the user triggers `Extract To...` and confirms a target directory
- **THEN** the extraction task starts with the chosen destination

### Requirement: User Settings For Archive Defaults
The system SHALL provide settings for default archive format, default split size, default output directory, and Windows compatibility sanitization toggle.

#### Scenario: Apply saved defaults to new tasks
- **WHEN** the user configures defaults in settings
- **THEN** subsequent new tasks prefill parameters from saved settings

#### Scenario: Override defaults per task
- **WHEN** the user modifies parameters for a specific task before start
- **THEN** the task uses overridden values without altering saved defaults unless explicitly saved
