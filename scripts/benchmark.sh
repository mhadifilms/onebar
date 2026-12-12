#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .qa
swiftc -O -whole-module-optimization -swift-version 5 -parse-as-library -Xcc -DACCELERATE_NEW_LAPACK \
  Sources/OneBarCore/{Utilities,Embedding,Pointer}.swift scripts/Benchmark.swift \
  -framework Accelerate -lz -o .qa/benchmark
models="$HOME/Applications/onebar.app/Contents/Resources/Models"
if [[ ! -d "$models" ]]; then ./scripts/fetch-models.sh; models=Resources/Models; fi
exec .qa/benchmark "$models"
