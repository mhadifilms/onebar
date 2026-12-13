#!/bin/bash
# Renders panel states to PNG without taking keyboard focus. The harness orders the
# panel in beneath the desktop, where it is never seen, and it is captured by window id.
#
#   scripts/preview-panel.sh [--light|--dark] [--out DIR] state...
#
# States: empty app-results results second action review review-long busy busy-rows none footer long typing queue queue-typing
#         answer answer-long answer-job draft keyboard motion
# ONEBAR_PREVIEW_BIN picks the harness binary (default .qa/PanelPreview).
set -euo pipefail
cd "$(dirname "$0")/.."
look=system
out=.qa
bin="${ONEBAR_PREVIEW_BIN:-.qa/PanelPreview}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --light) look=light; shift ;;
    --dark) look=dark; shift ;;
    --out) out="$2"; shift 2 ;;
    *) break ;;
  esac
done
mkdir -p "$out" "$(dirname "$bin")"
if [[ ! -x "$bin" || Sources/onebar/Panel.swift -nt "$bin" || scripts/PanelPreview.swift -nt "$bin" ]]; then
  swiftc -swift-version 5 -parse-as-library Sources/onebar/Panel.swift scripts/PanelPreview.swift -o "$bin"
fi
for name in "$@"; do
  id="$out/$name.id"; rm -f "$id"
  "$bin" "$name" "$id" "$look" &
  pid=$!
  trap 'kill "$pid" 2>/dev/null || true' EXIT
  for ((n=0; n<60; n++)); do
    if [[ -s "$id" ]]; then break; fi
    if ! kill -0 "$pid" 2>/dev/null; then wait "$pid"; exit 1; fi
    sleep 0.08
  done
  sleep 0.5
  screencapture -x -o -l"$(cat "$id")" "$out/$name.png"
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  trap - EXIT
done
