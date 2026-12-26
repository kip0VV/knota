#!/bin/bash
# The required current-release suite. One shared application compile per run,
# independent AppKit processes and synthetic libraries for every scenario.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
group="${1:-all}"
only=""
core_cases='production-build application note-features note-links reading-focus editor-library-resize reading-library-resize free-canvas canvas-table'
navigation_cases='library-tree navigation graph bottom-map controls window-profile panel-tabs'
profile_cases='local-profile profile-security profile-activity portable-planning attachments native-materials day-plan widget-journal profile-presentation settings-profile'
usage() { echo "Usage: $0 [all|core|navigation|profile|--only <scenario>|--list]" >&2; }
if [[ "$group" == --list ]]; then
  printf 'Groups and individual scenario names for --only:\ncore: %s\nnavigation: %s\nprofile: %s\nall: run all groups\n' "$core_cases" "$navigation_cases" "$profile_cases"
  exit 0
fi
if [[ "$group" == --only ]]; then
  [[ $# -eq 2 && -n "${2:-}" ]] || { usage; exit 2; }
  only="$2"
  case " $core_cases " in *" $only "*) group=core;; esac
  case " $navigation_cases " in *" $only "*) group=navigation;; esac
  case " $profile_cases " in *" $only "*) group=profile;; esac
  if [[ "$group" == --only || "$only" == *' '* ]]; then echo "Unknown scenario: $only" >&2; usage; exit 2; fi
else
  [[ $# -le 1 ]] || { usage; exit 2; }
fi
case "$group" in core|navigation|profile|all) ;; *) usage; exit 2;; esac
report_group="${only:+only-$only}"
report_group="${report_group:-$group}"
# Always run the current source, not a local before-snapshot/demo-only mode.
unset KNOTA_BASELINE KNOTA_WINDOW_QA_SOURCE KNOTA_PROFILE_DEMO_ONLY KNOTA_PROFILE_DEMO
run_dir="$(mktemp -d "${TMPDIR:-/tmp}/knota-current-release.XXXXXX")"
trap 'rm -rf -- "$run_dir"' EXIT
export KNOTA_QA_MODULE_DIR="${KNOTA_QA_MODULE_DIR:-$run_dir/core}"
# Synthetic day-boundary fixtures must not cross local midnight on CI. The
# separate journal model explicitly tests DST and arbitrary local time zones.
export TZ=UTC
mkdir -p "$repo/build/current-release/$report_group"
source "$repo/scripts/qa-native-build.sh"
# A deliberate model-only or Xcode-only targeted run need not compile the
# QA app module at all. Default/CI groups still build it before any harness.
case "$only" in production-build|reading-focus|local-profile|profile-security|profile-activity|attachments) ;;
  *) qa_build_application_module "$repo" "$KNOTA_QA_MODULE_DIR" 2>&1 | tee "$repo/build/current-release/$report_group/shared-build.log" ;;
esac
failed=()
ran=0
run_case() {
  local name="$1" script="$2"; shift 2
  [[ -z "$only" || "$name" == "$only" ]] || return 0
  ran=$((ran+1))
  printf '\n===== %s =====\n' "$name"
  if bash "$repo/scripts/$script" "$@" 2>&1 | tee "$repo/build/current-release/$report_group/$name.log"; then
    printf 'PASS %s\n' "$name"
  else
    failed+=("$name")
    printf 'FAIL %s (independent scenarios will still run)\n' "$name" >&2
  fi
}
run_core() {
  run_case production-build build.sh --native
  run_case application test.sh
  run_case note-features test-note-features.sh
  run_case note-links test-note-links.sh
  run_case reading-focus test-reading-focus.sh
  run_case editor-library-resize test-library-editor-resize.sh
  run_case reading-library-resize test-reading-library-resize.sh
  run_case free-canvas test-free-canvas.sh
  run_case canvas-table test-canvas-table-revision.sh
}
run_navigation() {
  run_case library-tree test-library-tree-revision.sh
  run_case navigation test-navigation-revision.sh
  run_case graph test-connections-map.sh
  export BOTTOM_MAP_QA_BUILD="$repo/build/bottom-map-qa" BOTTOM_MAP_SNAPSHOTS="$repo/build/bottom-map-qa/snapshots"
  run_case bottom-map test-bottom-map-acceptance.sh
  export CONTROL_SNAPSHOTS="$repo/build/controls-audit"
  mkdir -p "$CONTROL_SNAPSHOTS"
  run_case controls test-controls-audit.sh
  export KNOTA_WINDOW_QA_BUILD="$repo/build/window-profile-qa"
  run_case window-profile test-window-profile-visuals.sh
  run_case panel-tabs test-workspace.sh --panel-tabs
}
run_profile() {
  run_case local-profile test-local-profile.sh
  run_case profile-security test-profile-security.sh
  run_case profile-activity test-profile-activity.sh
  run_case portable-planning test-portable-planning.sh
  run_case attachments test-attachments.sh
  run_case native-materials test-native-materials.sh
  run_case day-plan test-day-plan.sh
  run_case widget-journal test-widget-journal-processes.sh
  export PROFILE_CONTROL_SNAPSHOTS="$repo/build/profile-controls"
  mkdir -p "$PROFILE_CONTROL_SNAPSHOTS"
  run_case profile-presentation test-controls-audit.sh --profile-presentation
  export KNOTA_SETTINGS_QA_BUILD="$repo/build/settings-redesign-qa"
  run_case settings-profile test-settings-redesign.sh
}
case "$group" in
  core) run_core ;;
  navigation) run_navigation ;;
  profile) run_profile ;;
  all) run_core; run_navigation; run_profile ;;
esac
if [[ "$ran" -eq 0 ]]; then echo 'FAIL: no scenario executed' >&2; exit 1; fi
if [[ ${#failed[@]} -ne 0 ]]; then
  printf '\nFAIL current-release/%s: %s\n' "$report_group" "${failed[*]}" >&2
  exit 1
fi
printf '\nPASS current-release/%s (%s scenarios)\n' "$report_group" "$ran"
