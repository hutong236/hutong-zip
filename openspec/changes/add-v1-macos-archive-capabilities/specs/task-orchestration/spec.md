## ADDED Requirements

### Requirement: Unified Task Lifecycle
The system SHALL represent each archive job as a task with lifecycle states `pending`, `running`, `success`, `failed`, and `canceled`.

#### Scenario: State transitions for successful task
- **WHEN** a new task is submitted and executes without error
- **THEN** the task transitions from `pending` to `running` to `success`

#### Scenario: State transitions for failed task
- **WHEN** a running task encounters a processing error
- **THEN** the task transitions to `failed`
- **AND** the final state includes normalized error code and message

### Requirement: Task Cancelation And Retry
The system SHALL allow users to cancel running tasks and retry failed tasks with the last-used parameters.

#### Scenario: Cancel running task
- **WHEN** the user triggers cancel for a `running` task
- **THEN** the system stops the underlying engine process
- **AND** the task state becomes `canceled`

#### Scenario: Retry failed task
- **WHEN** the user triggers retry for a `failed` task
- **THEN** the system creates a new execution attempt using previous task parameters
- **AND** the original task record remains available for audit

### Requirement: Task Isolation And Responsiveness
The system SHALL isolate task failures and SHALL keep the UI responsive during long-running archive operations.

#### Scenario: Failure isolation
- **WHEN** one task fails in a multi-task queue
- **THEN** other queued or running tasks continue according to scheduler policy

#### Scenario: Responsive UI during large file processing
- **WHEN** the system processes an archive workload of at least `1GB`
- **THEN** users can still interact with task controls such as view status and cancel

### Requirement: Local Task Logs And Diagnostics
The system SHALL persist task logs locally, including timestamps, normalized error codes, and engine execution summary.

#### Scenario: Inspect failed task diagnostics
- **WHEN** a task fails
- **THEN** the user can open task details and view failure diagnostics for troubleshooting

#### Scenario: View recent task history
- **WHEN** the user opens recent tasks in any supported entrypoint
- **THEN** the system returns persisted task records sorted by latest update time
