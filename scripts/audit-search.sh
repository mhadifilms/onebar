#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .qa
./scripts/fetch-models.sh
swift build --build-system native
swiftc -swift-version 5 -parse-as-library -I .build/debug/Modules -Xcc -DACCELERATE_NEW_LAPACK \
   .build/debug/onebar.build/*.swift.o scripts/SearchAudit.swift \
   -framework Carbon -framework Accelerate -lz -o .qa/search-audit
exec .qa/search-audit
