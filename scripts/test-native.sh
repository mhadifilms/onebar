#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:---native}"
case "$mode" in
  --native|--helper) ;;
  *) echo "Usage: $0 [--native | --helper]" >&2; exit 2 ;;
esac
mkdir -p .qa
./scripts/fetch-models.sh
swift build --build-system native
fixture=".qa/FixtureHost"
if [[ "$mode" == --helper ]]; then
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
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
fi
swiftc -parse-as-library -swift-version 5 scripts/FixtureHost.swift -o "$fixture"
if [[ "$mode" == --helper ]]; then codesign --force --sign - "$app"; fi
swiftc -swift-version 5 -parse-as-library -I .build/debug/Modules -Xcc -DACCELERATE_NEW_LAPACK .build/debug/onebar.build/*.swift.o -framework Carbon -framework Accelerate -lz  scripts/NativeFixtureCheck.swift -o .qa/NativeFixtureCheck
nonce=$(uuidgen)
"$fixture" "$nonce" > .qa/fixture.log & host=$!
trap 'kill "$host" 2>/dev/null || true; wait "$host" 2>/dev/null || true' EXIT
sleep 0.8
.qa/NativeFixtureCheck "$host" "$nonce" "$mode"
for _ in {1..20}; do [[ -s .qa/fixture.log ]] && break; sleep 0.05; done
grep -Fx "Exact fixture result verified" .qa/fixture.log
