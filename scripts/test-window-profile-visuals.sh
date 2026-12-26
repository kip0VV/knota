#!/bin/bash
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
code="${KNOTA_WINDOW_QA_SOURCE:-$project}"
here="$project/Tests/WindowProfileVisuals"
out="${KNOTA_WINDOW_QA_BUILD:-$(mktemp -d /tmp/knota-window-profile-visuals.XXXXXXXX)}"
printf 'Window/profile visual output: %s\n' "$out"
mkdir -p "$out/native/KnotaVisual.app/Contents/MacOS" "$out/native/KnotaVisual.app/Contents/Resources" "$out/snapshots"
app="$out/native/KnotaVisual.app"; cp "$code"/Resources/{*.js,*.css,AppIcon.icns} "$app/Contents/Resources"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>io.github.kip0vv.SimpleNotes.window-profile-visuals</string><key>CFBundleExecutable</key><string>KnotaVisual</string><key>CFBundleName</key><string>KnotaVisual</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
flags=(); if [[ "${KNOTA_BASELINE:-0}" != 1 ]]; then flags+=("-D" "PROFILE_VISUALS"); fi
files=(); while IFS= read -r -d '' f; do files+=("$f"); done < <(find "$code/Sources" -name '*.swift' ! -name main.swift -print0)
# Reproducible fingerprint of every compiled production source and bundled
# renderer asset, independent of absolute checkout and fixture paths.
python3 - "$code" <<'FINGERPRINT' | tee "$out/source-fingerprint.txt"
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
files = list(root.joinpath("Sources").rglob("*.swift"))
resources = root.joinpath("Resources")
files += list(resources.glob("*.js")) + list(resources.glob("*.css")) + [resources / "AppIcon.icns"]
digest = hashlib.sha256()
for path in sorted(files,key=lambda p:p.relative_to(root).as_posix()):
    digest.update(path.relative_to(root).as_posix().encode()); digest.update(b"\0")
    digest.update(hashlib.sha256(path.read_bytes()).digest())
print("Production sources and renderer resources SHA256:",digest.hexdigest())
FINGERPRINT
source "$project/scripts/qa-native-build.sh"
qa_swiftc "$code" -whole-module-optimization -num-threads 2 -swift-version 5 ${flags[@]+"${flags[@]}"} "${files[@]}" "$here/main.swift" -framework Cocoa -framework WebKit -framework QuartzCore -framework Carbon -framework UserNotifications -framework CoreML -framework EventKit -framework Security -framework LocalAuthentication -o "$app/Contents/MacOS/KnotaVisual" 2>&1 | tee "$out/build.log"
export KNOTA_WINDOW_QA_SNAPSHOTS="$out/snapshots" KNOTA_WINDOW_QA_FIXTURE="$(mktemp -d /tmp/KnotaWindowVisuals-XXXXXXXX)"
cleanup() {
  case "$KNOTA_WINDOW_QA_FIXTURE" in /tmp/KnotaWindowVisuals-????????) [[ ! -L "$KNOTA_WINDOW_QA_FIXTURE" ]] && /bin/rm -rf -- "$KNOTA_WINDOW_QA_FIXTURE";; esac
}
trap cleanup EXIT
python3 -u - "$out/timeout-sample.txt" "$app/Contents/MacOS/KnotaVisual" <<'PYTHON' 2>&1 | tee "$out/native.log"
import subprocess, sys
process = subprocess.Popen(sys.argv[2:])
try:
    sys.exit(process.wait(timeout=180))
except subprocess.TimeoutExpired:
    print("FAIL: native window/profile acceptance exceeded 180 seconds", flush=True)
    try:
        subprocess.run(["/usr/bin/sample", str(process.pid), "3", "1", "-file", sys.argv[1]], timeout=15, check=False)
        # Preserve the actual blocked main-thread sample in the Actions log even
        # if artifact upload later fails. The sample contains only fixture code.
        from pathlib import Path
        path = Path(sys.argv[1])
        if path.is_file():
            print("BEGIN NATIVE TIMEOUT SAMPLE", flush=True)
            print(path.read_text(errors="replace")[:24000], flush=True)
            print("END NATIVE TIMEOUT SAMPLE", flush=True)
    except (OSError, subprocess.TimeoutExpired):
        pass
    process.terminate()
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
    sys.exit(124)
PYTHON
