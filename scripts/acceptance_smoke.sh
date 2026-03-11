#!/usr/bin/env bash
set -euo pipefail

# PRD section 12 acceptance matrix (auto + manual placeholders)
# Prerequisites:
# 1) 7zz available in PATH
# 2) built binary at .build/debug/hutong-zip
# Optional env vars:
#   BIN=.build/debug/hutong-zip
#   WORKDIR=/tmp/hutong-zip-smoke
#   SAMPLE_MB=128
#   SPLIT_MB=32

BIN="${BIN:-.build/debug/hutong-zip}"
WORKDIR="${WORKDIR:-/tmp/hutong-zip-smoke}"
SAMPLE_MB="${SAMPLE_MB:-128}"
SPLIT_MB="${SPLIT_MB:-32}"
APP_GROUP_PATH="${APP_GROUP_PATH:-$WORKDIR/app-group}"

rm -rf "$WORKDIR"
mkdir -p "$WORKDIR/input" "$WORKDIR/output"
mkdir -p "$APP_GROUP_PATH"

if ! command -v 7zz >/dev/null 2>&1 && ! command -v 7z >/dev/null 2>&1; then
  echo "Missing prerequisite: 7zz/7z not found in PATH." >&2
  exit 2
fi

if [[ ! -x "$BIN" ]]; then
  echo "Missing prerequisite: binary not found at $BIN" >&2
  echo "Run: swift build" >&2
  exit 2
fi

pass() { echo "[PASS] $*"; }
fail() { echo "[FAIL] $*" >&2; exit 1; }
manual() { echo "[MANUAL] $*"; }

# Prepare sample data

dd if=/dev/urandom of="$WORKDIR/input/sample.bin" bs=1m count="$SAMPLE_MB" 2>/dev/null
echo "hello" > "$WORKDIR/input/readme.txt"

# 1) Split compress + full restore
env HUTONG_ZIP_APP_GROUP_PATH="$APP_GROUP_PATH" "$BIN" compress --format 7z --output "$WORKDIR/output" --name split-archive --split "$SPLIT_MB" "$WORKDIR/input"
ARCHIVE_001="$WORKDIR/output/split-archive.7z.001"
[[ -f "$ARCHIVE_001" ]] || fail "Case1: split archive .001 not found"
mkdir -p "$WORKDIR/output/restore"
env HUTONG_ZIP_APP_GROUP_PATH="$APP_GROUP_PATH" "$BIN" extract --output "$WORKDIR/output/restore" "$ARCHIVE_001"
[[ -f "$WORKDIR/output/restore/input/sample.bin" ]] || fail "Case1: restored file missing"
pass "Case1 split+restore"

# 2) Password protection wrong/correct
env HUTONG_ZIP_APP_GROUP_PATH="$APP_GROUP_PATH" "$BIN" compress --format 7z --output "$WORKDIR/output" --name secure --password 123456 "$WORKDIR/input"
set +e
mkdir -p "$WORKDIR/output/wrong-pass"
WRONG_OUTPUT=$(env HUTONG_ZIP_APP_GROUP_PATH="$APP_GROUP_PATH" "$BIN" extract --output "$WORKDIR/output/wrong-pass" --password wrong "$WORKDIR/output/secure.7z" 2>&1)
WRONG_PASS_EXIT=$?
set -e
if [[ "$WRONG_PASS_EXIT" -eq 0 ]]; then
  fail "Case2: wrong password expected failure"
fi
if ! echo "$WRONG_OUTPUT" | grep -Eq "E1001|密码错误"; then
  fail "Case2: wrong password should expose E1001/password error"
fi
mkdir -p "$WORKDIR/output/correct-pass"
env HUTONG_ZIP_APP_GROUP_PATH="$APP_GROUP_PATH" "$BIN" extract --output "$WORKDIR/output/correct-pass" --password 123456 "$WORKDIR/output/secure.7z"
[[ -f "$WORKDIR/output/correct-pass/input/sample.bin" ]] || fail "Case2: correct password restore missing"
pass "Case2 password retry"

# 3) Finder context menu -> task visible in main window (manual)
manual "Case3 Finder context menu integration requires signed app + Finder extension runtime"

# 4) Menu bar extraction + Notification Center (manual)
manual "Case4 menu bar + notification requires SwiftUI app runtime"

# 5) Missing middle volume should stop and report missing filename
rm -f "$WORKDIR/output/split-archive.7z.002" || true
set +e
mkdir -p "$WORKDIR/output/missing-volume"
MISSING_OUTPUT=$(env HUTONG_ZIP_APP_GROUP_PATH="$APP_GROUP_PATH" "$BIN" extract --output "$WORKDIR/output/missing-volume" "$ARCHIVE_001" 2>&1)
MISSING_EXIT=$?
set -e
if [[ "$MISSING_EXIT" -eq 0 ]]; then
  fail "Case5: extract should fail when middle volume is missing"
fi
if ! echo "$MISSING_OUTPUT" | grep -Eq "E1002|缺失分卷|\.002"; then
  fail "Case5: missing volume message should include E1002 or missing filename"
fi
pass "Case5 missing volume detection"

# 6) No write permission output directory returns clear error
mkdir -p "$WORKDIR/no-write"
chmod 500 "$WORKDIR/no-write"
set +e
PERM_OUTPUT=$(env HUTONG_ZIP_APP_GROUP_PATH="$APP_GROUP_PATH" "$BIN" compress --format zip --output "$WORKDIR/no-write" --name no-write "$WORKDIR/input/readme.txt" 2>&1)
PERM_EXIT=$?
set -e
chmod 700 "$WORKDIR/no-write"
if [[ "$PERM_EXIT" -eq 0 ]]; then
  fail "Case6: expected permission failure"
fi
if ! echo "$PERM_OUTPUT" | grep -Eq "E1004|E1005|权限|不可写|permission"; then
  fail "Case6: expected permission-related error output"
fi
pass "Case6 no-write output"

# 7) Sanitization check
env HUTONG_ZIP_APP_GROUP_PATH="$APP_GROUP_PATH" "$BIN" compress --format zip --output "$WORKDIR/output" --name clean "$WORKDIR/input"
if unzip -l "$WORKDIR/output/clean.zip" | grep -E "__MACOSX|\.DS_Store|\._"; then
  fail "Case7 sanitization failed"
fi
pass "Case7 windows metadata sanitization"

echo "Acceptance matrix completed."
