#!/bin/bash
# Actual material routes and stale identity / cold portable-library checks.
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
test_app="$project_root/build/NativeMaterialsTests.app"
mkdir -p "$test_app/Contents/MacOS" "$test_app/Contents/Resources"
cat > "$test_app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.kip0vv.knota.native-materials-tests</string>
<key>CFBundleName</key><string>NativeMaterialsTests</string>
<key>CFBundleExecutable</key><string>NativeMaterialsTests</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
cp "$project_root"/Resources/*.js "$project_root"/Resources/*.css "$test_app/Contents/Resources/"
source_files=()
while IFS= read -r -d '' source_file; do source_files+=("$source_file"); done < <(find "$project_root/Sources" -name '*.swift' ! -name main.swift -print0)
suite=NativeMaterials
source "$project_root/scripts/qa-native-build.sh"
qa_swiftc "$project_root" -swift-version 5 "${source_files[@]}" "$project_root/Tests/$suite/main.swift" \
  -framework Cocoa -framework WebKit -framework QuartzCore -framework Carbon -framework UserNotifications \
  -framework CoreML -framework EventKit -o "$test_app/Contents/MacOS/NativeMaterialsTests"
python3 -u "$project_root/scripts/run-native-test.py" --sample "$project_root/build/native-materials.sample.txt" -- "$test_app/Contents/MacOS/NativeMaterialsTests" "$@" 2>&1 | tee "$project_root/build/native-materials-test-result.txt"
