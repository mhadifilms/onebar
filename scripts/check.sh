#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .qa
if [[ ! -x .qa/check || -n "$(find Sources/OneBarCore Sources/onebar/Panel.swift scripts/Check.swift -newer .qa/check -print -quit)" ]]; then
  swiftc -D DEBUG -Xcc -DACCELERATE_NEW_LAPACK -swift-version 5 -parse-as-library Sources/OneBarCore/*.swift Sources/onebar/Panel.swift scripts/Check.swift -o .qa/check
fi
exec .qa/check "$@"
