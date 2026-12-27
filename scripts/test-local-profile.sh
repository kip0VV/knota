#!/bin/bash
# Isolated Foundation/ImageIO model, one compiler and synthetic roots. Never opens knota.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "${TMPDIR:-/tmp}/knota-profile-run.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
xcrun swiftc -swift-version 5 Sources/SimpleNotes/LocalProfile*.swift Sources/SimpleNotes/ProfilePagePreferences.swift Tests/LocalProfile/main.swift -o "$stage/profile-test"
"$stage/profile-test"
