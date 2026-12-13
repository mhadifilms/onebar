#!/bin/bash
# Command Line Tools ships Swift and the SDK without XCTest. Reuse the SwiftPM module
# and run exactly the same cases from a tiny executable on a CLT-only installation.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .qa
./scripts/fetch-models.sh
swift build --build-system native
swiftc -D ONEBAR_PORTABLE_TESTS -swift-version 5 -parse-as-library \
  -I .build/debug/Modules -Xcc -DACCELERATE_NEW_LAPACK \
  -Xlinker -filelist -Xlinker .build/debug/onebar.product/Objects.LinkFileList Tests/OneBarCoreTests/*.swift \
  -framework Carbon -framework Accelerate -lz -o .qa/tests
exec .qa/tests
