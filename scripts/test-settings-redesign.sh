#!/bin/bash
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
out="${KNOTA_SETTINGS_QA_BUILD:-$(mktemp -d /tmp/knota-settings-redesign-qa.XXXXXXXX)}"
printf 'Settings redesign native evidence: %s\n' "$out"
app="$out/SettingsRedesign.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$out/snapshots"
cp "$project"/Resources/{*.js,*.css,AppIcon.icns} "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>io.github.kip0vv.SimpleNotes.settings-redesign-qa</string><key>CFBundleExecutable</key><string>SettingsRedesign</string><key>CFBundleName</key><string>SettingsRedesign</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
files=();while IFS= read -r -d '' f; do files+=("$f");done < <(find "$project/Sources" -name '*.swift' ! -name main.swift -print0)
python3 - "$project" <<'PYTHON' | tee "$out/source-fingerprint.txt"
import hashlib,pathlib,sys
root=pathlib.Path(sys.argv[1])
files=list((root/"Sources").rglob("*.swift"))
resources=root/"Resources"
files+=list(resources.glob("*.js"))+list(resources.glob("*.css"))+[resources/"AppIcon.icns"]
digest=hashlib.sha256()
for path in sorted(files,key=lambda p:p.relative_to(root).as_posix()):
    digest.update(path.relative_to(root).as_posix().encode());digest.update(b"\0")
    digest.update(hashlib.sha256(path.read_bytes()).digest())
print("Production sources and renderer resources SHA256:",digest.hexdigest())
PYTHON
source "$project/scripts/qa-native-build.sh"
qa_swiftc "$project" -whole-module-optimization -num-threads 2 -swift-version 5 "${files[@]}" "$project/Tests/SettingsRedesign/main.swift" "$project/Tests/SettingsRedesign/PrivateProfileFlow.swift" "$project/Tests/QA/LaunchServicesHarness.swift" \
  -framework Cocoa -framework WebKit -framework QuartzCore -framework Carbon -framework UserNotifications \
  -framework CoreML -framework EventKit -framework Security -framework LocalAuthentication -o "$app/Contents/MacOS/SettingsRedesign" 2>&1 | tee "$out/build.log"
settingsFixture="$(mktemp -d /tmp/KnotaSettingsRedesign-XXXXXXXX)"
profileFixture="$(mktemp -d /tmp/KnotaSettingsRedesign-XXXXXXXX)"
demoFixture=""
if [[ "${KNOTA_PROFILE_DEMO:-0}" == 1 ]]; then demoFixture="$(mktemp -d /tmp/KnotaSettingsRedesign-XXXXXXXX)"; fi
export KNOTA_SETTINGS_FIXTURE="$settingsFixture"
export KNOTA_SETTINGS_SNAPSHOTS="$out/snapshots"
cleanup() {
  for fixture in "$settingsFixture" "$profileFixture" "$demoFixture"; do
    case "$fixture" in /tmp/KnotaSettingsRedesign-????????) [[ ! -L "$fixture" ]] && /bin/rm -rf -- "$fixture";; esac
  done
}
trap cleanup EXIT
run() {
  local name="$1";shift
  if [[ "$name" == profile-seed || "$name" == profile-cold || "$name" == profile-photo-probe ]]; then
    # The native file chooser uses an AppKit service; launch the isolated
    # bundle via LaunchServices as a real foreground application.
    python3 -u "$project/scripts/qa/run-native-launchservices.py" \
      --app "$app" --output "$out" --suite profile --name "$name" --timeout 240 2>&1 | tee "$out/$name.log"
    return
  fi
  python3 -u - "$out/$name.sample.txt" "$app/Contents/MacOS/SettingsRedesign" "$@" <<'PYTHON' 2>&1 | tee "$out/$name.log"
import subprocess,sys,pathlib
process=subprocess.Popen(sys.argv[2:])
try:
    sys.exit(process.wait(timeout=240))
except subprocess.TimeoutExpired:
    print("FAIL: settings QA native process exceeded 240s",flush=True)
    try:
        path=pathlib.Path(sys.argv[1])
        subprocess.run(["/usr/bin/sample",str(process.pid),"3","1","-file",str(path)],check=False,timeout=15)
        if path.is_file(): print(path.read_text(errors="replace")[:20000],flush=True)
    except (OSError,subprocess.TimeoutExpired):
        pass
    process.terminate()
    try: process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        process.kill();process.wait()
    sys.exit(124)
PYTHON
}
# Both paths are isolated and report their own failures. The same compiler
# output is reused, but the settings profile cannot affect the page fixture.
exitCode=0
if [[ -n "$demoFixture" ]]; then
  export KNOTA_SETTINGS_FIXTURE="$demoFixture"
  run profile-demo --profile-demo || exitCode=$?
fi
if [[ "${KNOTA_PROFILE_DEMO_ONLY:-0}" == 1 ]]; then
  [[ -n "$demoFixture" ]] || { echo "KNOTA_PROFILE_DEMO_ONLY requires KNOTA_PROFILE_DEMO=1" >&2; exit 2; }
  exit "$exitCode"
fi
export KNOTA_SETTINGS_FIXTURE="$settingsFixture"
run seed && run cold --cold || exitCode=$?
export KNOTA_SETTINGS_FIXTURE="$profileFixture"
if run profile-seed --profile-seed; then
  run profile-cold --profile-cold || exitCode=$?
else
  exitCode=$?
  # Independent AppKit/XPC diagnostic only if the actual profile run failed.
  # Its result cannot turn the product failure into a pass.
  echo "Running independent native file-panel diagnostic after profile-seed failure"
  run profile-photo-probe --profile-photo-probe || true
fi
exit "$exitCode"
