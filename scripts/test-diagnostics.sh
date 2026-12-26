#!/bin/bash
# Explicit opt-in checks for broader hardware/UI and long visual diagnostics.
# These are not repeated on every current-release CI run.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
case_name="${1:---list}"
if [[ "$case_name" == --list ]]; then
  cat <<'LIST'
calendar          calendar permission/lifecycle and library navigation
canvas-text       editing, resizing, color and font of board text objects
date-board        full native date board including both scroll axes
semantic          semantic model, exclusion flags and native file operations
workspace         exhaustive free-panel and saved-layout diagnostics
editor-inspector  reading inspector fit/cap and live editor transitions
visual-lifecycle  extended reader/map/trash before/after screenshots
LIST
  exit 0
fi
shift
case "$case_name" in
  workspace) exec bash "$repo/scripts/test-workspace.sh" "$@" ;;
  editor-inspector) exec bash "$repo/scripts/test-workspace.sh" --editor-inspector "$@" ;;
  visual-lifecycle) exec bash "$repo/scripts/qa/visual-lifecycle.sh" "$@" ;;
  calendar) suite=CalendarLibrary; executable=CalendarLibraryTests; domain=io.github.kip0vv.SimpleNotes.calendar-library-tests ;;
  canvas-text) suite=CanvasTextRevision; executable=CanvasTextRevisionTests; domain=io.github.kip0vv.SimpleNotes.canvas-text-revision-tests ;;
  date-board) suite=DateBoard; executable=DateBoardTests; domain=io.github.kip0vv.SimpleNotes.date-board-tests ;;
  semantic) suite=SemanticGrouping; executable=SemanticGroupingTests; domain=io.github.kip0vv.SimpleNotes.semantic-tests ;;
  *) echo 'Usage: test-diagnostics.sh --list' >&2; exit 2 ;;
esac
mkdir -p "$repo/build/diagnostics/$case_name"
output="$repo/build/diagnostics/$case_name"
stage="$(mktemp -d "${TMPDIR:-/tmp}/knota-diagnostic.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app="$stage/$executable.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
/usr/libexec/PlistBuddy -c "Add CFBundleIdentifier string $domain" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add CFBundleExecutable string $executable" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add CFBundlePackageType string APPL' "$app/Contents/Info.plist"
cp "$repo"/Resources/*.js "$repo"/Resources/*.css "$app/Contents/Resources/"
if [[ "$case_name" == semantic ]]; then
  # The same explicitly selected model-prepare path as the former semantic test.
  python3 "$repo/scripts/prepare-semantic-model.py"
  ln -sfn "$repo/build/semantic-model" "$app/Contents/Resources/SemanticModel"
  set -- "$repo/Tests/SemanticGrouping/tokenizer-reference.json" "$output" "$@"
fi
source "$repo/scripts/qa-native-build.sh"
files=();while IFS= read -r -d '' file; do files+=("$file");done < <(find "$repo/Sources" -name '*.swift' ! -name main.swift -print0)
qa_swiftc "$repo" -swift-version 5 -whole-module-optimization -num-threads 2 "${files[@]}" "$repo/Tests/$suite/main.swift" \
  -framework Cocoa -framework WebKit -framework QuartzCore -framework Carbon -framework UserNotifications \
  -framework CoreML -framework EventKit -o "$app/Contents/MacOS/$executable" 2>&1 | tee "$output/build.log"
python3 -u "$repo/scripts/run-native-test.py" --sample "$output/timeout.sample.txt" -- "$app/Contents/MacOS/$executable" "$@" 2>&1 | tee "$output/runtime.log"
