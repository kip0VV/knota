#!/bin/bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/knota-profile-security.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
sources="$repo/Sources/SimpleNotes"
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$tmp/cache" \
  "$sources/ProfileSecurityController.swift" "$sources/ProfileSecurityWidgetGate.swift" \
  "$sources/DayPlanCarry.swift" "$sources/DayPlanWidgetIntents.swift" \
  "$repo/Tests/ProfileSecurity/main.swift" -o "$tmp/security-tests"
"$tmp/security-tests"
