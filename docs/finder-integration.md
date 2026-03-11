# Finder Integration Wiring

This repository now includes a Finder action executable and XPC bridge contract used by the desktop app.

## Components

- `hutong-zip-app`
  - Starts the shared `TaskOrchestrator`.
  - Hosts a named XPC service (default `com.hutong.zip.xpc`).
- `hutong-zip-finder-action`
  - Implements the four Finder context actions:
    - `compress-zip`
    - `compress-7z`
    - `extract-here`
    - `extract-to`
  - Connects to the named XPC service and submits tasks via XPC.

## Shared App Group Paths

By default: `~/Library/Group Containers/group.com.hutong.zip`

Override for development/testing:

```bash
env HUTONG_ZIP_APP_GROUP_PATH=/tmp/hutong-zip-group HUTONG_ZIP_XPC_SERVICE=com.hutong.zip.dev .build/debug/hutong-zip-app
```

The following shared files are used:

- `tasks.sqlite`
- `settings.json`

## Manual Verification

1. Start desktop app target (`hutong-zip-app`).
2. Invoke finder action executable, e.g.:

```bash
.build/debug/hutong-zip-finder-action compress-zip /path/to/file
```

3. Confirm task appears in app task list and in shared DB-backed recent task list.
