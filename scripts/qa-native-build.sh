#!/bin/bash
# Shared QA-only compilation of the exact production Swift sources. Standalone
# test scripts keep their old compile path when not run in a consolidated suite.
# The library is never part of the installed app or release artifacts.
qa_source_fingerprint() {
  python3 - "$1" <<'PY'
import hashlib,pathlib,sys
root=pathlib.Path(sys.argv[1]).resolve()
sha=hashlib.sha256()
for file in sorted(root.joinpath('Sources').rglob('*.swift')):
    if file.name == 'main.swift':
        continue
    sha.update(file.relative_to(root).as_posix().encode());sha.update(b'\0')
    sha.update(hashlib.sha256(file.read_bytes()).digest())
print(sha.hexdigest())
PY
}

qa_build_application_module() {
  local root="$1" module="$2" fingerprint file
  fingerprint="$(qa_source_fingerprint "$root")" || return
  mkdir -p "$module" || return
  if [[ -f "$module/source.sha256" ]]; then
    if [[ "$(cat "$module/source.sha256")" != "$fingerprint" ]]; then
      echo "FAIL: production sources changed during this QA run; start a fresh run." >&2
      return 1
    fi
    [[ -f "$module/KnotaQACore.swiftmodule" && -f "$module/libKnotaQACore.dylib" ]] || {
      echo 'FAIL: incomplete shared QA module.' >&2; return 1;
    }
    return 0
  fi
  local sources=()
  while IFS= read -r -d '' file; do sources+=("$file"); done < <(find "$root/Sources" -name '*.swift' ! -name main.swift -print0)
  echo "QA shared production module SHA256: $fingerprint"
  # PROFILE_VISUALS adds only onboarding diagnostic print statements to the
  # app sources (the native window/profile harness already uses that flag).
  xcrun swiftc -swift-version 5 -parse-as-library -enable-testing -emit-library -emit-module \
    -module-name KnotaQACore -emit-module-path "$module/KnotaQACore.swiftmodule" \
    -whole-module-optimization -num-threads 2 -D PROFILE_VISUALS "${sources[@]}" \
    -framework Cocoa -framework WebKit -framework JavaScriptCore -framework PDFKit \
    -framework QuartzCore -framework Carbon -framework UserNotifications -framework CoreML \
    -framework EventKit -framework Security -framework LocalAuthentication \
    -Xlinker -install_name -Xlinker '@rpath/libKnotaQACore.dylib' \
    -o "$module/libKnotaQACore.dylib" || return
  # Do not publish a cache sentinel for a mixed or failed build.
  [[ "$(qa_source_fingerprint "$root")" == "$fingerprint" ]] || {
    echo 'FAIL: production sources changed during shared QA compilation.' >&2; return 1;
  }
  printf '%s\n' "$fingerprint" > "$module/source.sha256"
}

qa_swiftc() {
  local root="$1"; shift
  if [[ -z "${KNOTA_QA_MODULE_DIR:-}" ]]; then
    xcrun swiftc "$@"
    return
  fi
  qa_build_application_module "$root" "$KNOTA_QA_MODULE_DIR" || return
  (
    set -euo pipefail
    local staging arg target count=0
    staging="$(mktemp -d "$KNOTA_QA_MODULE_DIR/harness.XXXXXX")"
    trap 'rm -rf -- "$staging"' EXIT
    local args=()
    for arg in "$@"; do
      case "$arg" in
        "$root"/Sources/*.swift)
          # Already compiled into the exact QA module for this run.
          ;;
        *.swift)
          # The harness source stays untouched. @testable exposes exactly its
          # existing module-internal test seam without making app APIs public.
          target="$staging/$(basename "$arg")"
          [[ ! -e "$target" ]] || { echo "Duplicate harness basename: $arg" >&2; exit 1; }
          python3 - "$arg" "$target" <<'PY'
import json,pathlib,sys
source=pathlib.Path(sys.argv[1]).resolve()
output=pathlib.Path(sys.argv[2])
output.write_text('@testable import KnotaQACore\n#sourceLocation(file: '+json.dumps(str(source),ensure_ascii=False)+', line: 1)\n'+source.read_text(),encoding='utf-8')
PY
          args+=("$target"); count=$((count+1));;
        *) args+=("$arg");;
      esac
    done
    [[ "$count" -gt 0 ]] || { echo 'FAIL: no harness Swift sources supplied.' >&2; exit 1; }
    xcrun swiftc "${args[@]}" -I "$KNOTA_QA_MODULE_DIR" -L "$KNOTA_QA_MODULE_DIR" -lKnotaQACore \
      -Xlinker -rpath -Xlinker "$KNOTA_QA_MODULE_DIR"
  )
}
