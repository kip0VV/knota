#!/bin/bash
# Real Foundation model and WidgetKit's local action files in a synthetic root.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/knota-profile-activity-run.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
xcrun swiftc -swift-version 5 Sources/SimpleNotes/LocalProfile*.swift \
  Sources/SimpleNotes/{ProfilePagePreferences,ProfileActivity,ProfileSecurityWidgetGate,DayPlanCarry,DayPlanWidgetIntents}.swift \
  Tests/ProfileActivity/main.swift -framework AppIntents -framework WidgetKit -framework Security -o "$stage/profile-activity-test"
"$stage/profile-activity-test"
