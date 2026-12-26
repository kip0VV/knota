#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
run_root="$(mktemp -d "${TMPDIR:-/tmp}/knota-controls-audit.XXXXXX")"
trap 'rm -rf "$run_root"' EXIT
app="$run_root/ControlReferenceTests.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
/usr/libexec/PlistBuddy -c "Add CFBundleIdentifier string io.github.kip0vv.SimpleNotes.control-reference-tests" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add CFBundleExecutable string ControlReferenceTests" "$app/Contents/Info.plist"
cp "$project_root"/Resources/*.js "$project_root"/Resources/*.css "$app/Contents/Resources/"
suite=ControlsAudit
if [[ "${1:-}" == "--profile-presentation" ]]; then suite=ProfilePresentation; shift; fi
source_files=()
while IFS= read -r -d '' source_file; do source_files+=("$source_file"); done < <(find "$project_root/Sources" -name '*.swift' ! -name main.swift -print0)
source "$project_root/scripts/qa-native-build.sh"
qa_swiftc "$project_root" -whole-module-optimization -num-threads 3 -swift-version 5 "${source_files[@]}" "$project_root/Tests/$suite/main.swift" \
  -framework Cocoa -framework WebKit -framework QuartzCore -framework Carbon -framework UserNotifications \
  -framework CoreML -framework EventKit -o "$app/Contents/MacOS/ControlReferenceTests"
CONTROL_SNAPSHOTS="${CONTROL_SNAPSHOTS:-$run_root}" PROFILE_CONTROL_SNAPSHOTS="${PROFILE_CONTROL_SNAPSHOTS:-${CONTROL_SNAPSHOTS:-$run_root}}" \
  "$app/Contents/MacOS/ControlReferenceTests" "$@"
