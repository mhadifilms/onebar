#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
search=0
if [[ $# -eq 3 && "$1" == --search ]]; then
  search=1
elif [[ $# -gt 1 || ( $# -eq 1 && "$1" != --native ) ]]; then
  echo "Usage: $0 [--native | --search 'Running App' 'non-private topic']" >&2
  exit 2
fi
mkdir -p .qa
./scripts/fetch-models.sh
swift build --build-system native
swiftc -swift-version 5 -parse-as-library -I .build/debug/Modules -Xcc -DACCELERATE_NEW_LAPACK -Xlinker -filelist -Xlinker .build/debug/onebar.product/Objects.LinkFileList -framework Carbon -framework Accelerate -lz scripts/NativeFixtureCheck.swift -o .qa/NativeFixtureCheck
if [[ "${search:-0}" == 1 ]]; then
  exec .qa/NativeFixtureCheck "$@"
fi
# Exercise event dispatch without taking keyboard focus or capturing the screen.
swiftc -swift-version 5 -parse-as-library Sources/onebar/Panel.swift scripts/PanelPreview.swift -o .qa/PanelChecks
.qa/PanelChecks keyboard --check
.qa/PanelChecks typing --check
app=".qa/onebarFixture.app"
mkdir -p "$app/Contents/MacOS"
fixture="$app/Contents/MacOS/onebarFixture"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>onebarFixture</string>
<key>CFBundleIdentifier</key><string>local.onebar.repro.fixture</string>
<key>CFBundleName</key><string>onebarFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
swiftc -parse-as-library -swift-version 5 scripts/FixtureHost.swift -o "$fixture"
codesign --force --sign - "$app"
nonce=$(uuidgen)
"$fixture" "$nonce" > .qa/fixture.log & host=$!
trap 'kill "$host" 2>/dev/null || true; wait "$host" 2>/dev/null || true' EXIT
sleep 0.8
.qa/NativeFixtureCheck "$host" "$nonce"
for _ in {1..20}; do [[ -s .qa/fixture.log ]] && break; sleep 0.05; done
grep -Fx "Exact fixture result verified" .qa/fixture.log
grep -Fx "One background search verified" .qa/fixture.log
grep -Fx "One background task verified" .qa/fixture.log
grep -Fx "Task view verified" .qa/fixture.log
grep -Fx "Nested menu verified" .qa/fixture.log
