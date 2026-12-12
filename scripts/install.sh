#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --no-launch ) ]]; then
  echo "Usage: $0 [--no-launch]" >&2
  exit 2
fi
DEST="$HOME/Applications/onebar.app"
mkdir -p "$HOME/Applications"
STAGE=$(mktemp -d "$HOME/Applications/.onebar-install.XXXXXX")
trap 'if [[ -d "$STAGE/previous.app" && ! -e "$DEST" ]]; then mv "$STAGE/previous.app" "$DEST"; /usr/bin/open -g "$DEST"; fi
      if [[ ! -e "$STAGE/previous.app" ]]; then /usr/bin/python3 -c "import sys,shutil;shutil.rmtree(sys.argv[1],ignore_errors=True)" "$STAGE"; fi' EXIT
if [[ -e "$DEST" ]]; then
  [[ ! -L "$DEST" && "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$DEST/Contents/Info.plist")" == com.mhadifilms.onebar ]] || {
    echo "Another app already occupies $DEST" >&2
    exit 1
  }
  # Keep Keychain and Accessibility identity stable across rebuilds. Only reuse
  # the identity already signing this copy. A fresh install defaults to ad hoc.
  if [[ -z "${ONEBAR_IDENTITY:-}" ]]; then
    /usr/bin/codesign -d --extract-certificates="$STAGE/signing" "$DEST" 2>/dev/null
    if [[ -s "$STAGE/signing0" ]]; then
      identity=$(/usr/bin/shasum -a 1 "$STAGE/signing0" | /usr/bin/awk '{print toupper($1)}')
      if ! /usr/bin/security find-identity -v -p codesigning | /usr/bin/grep -F "$identity" >/dev/null; then
        echo "Original onebar signing identity missing. Set ONEBAR_IDENTITY explicitly to change it." >&2
        exit 1
      fi
      export ONEBAR_IDENTITY="$identity"
    fi
  fi
fi
./scripts/build.sh
/usr/bin/ditto out/onebar.app "$STAGE/onebar.app"
/usr/bin/codesign --verify --strict "$STAGE/onebar.app"
if [[ -e "$DEST" ]]; then
  # Terminate only the installed copy. Other processes and shortcuts remain untouched.
  swift -e 'import AppKit
  let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/onebar.app")
  for app in NSRunningApplication.runningApplications(withBundleIdentifier:"com.mhadifilms.onebar") where app.bundleURL?.standardizedFileURL.path == u.standardizedFileURL.path {
    guard app.terminate() else { exit(1) }
    for _ in 0..<60 where !app.isTerminated { RunLoop.current.run(until:Date().addingTimeInterval(0.05)) }
    if !app.isTerminated { exit(2) }
  }'
  mv "$DEST" "$STAGE/previous.app"
fi
if ! mv "$STAGE/onebar.app" "$DEST"; then
  if [[ -d "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$DEST"; fi
  exit 1
fi
if [[ -d "$STAGE/previous.app" ]]; then
  # A backup is a whole bundle. Never overlay it on top of stale resources.
  /usr/bin/python3 - "$STAGE/previous.app" out/previous.app <<'PY'
import pathlib, plistlib, shutil, sys
src, dest = map(pathlib.Path,sys.argv[1:])
if dest.is_symlink():
    raise SystemExit("Refusing to replace a symlink at the backup path.")
if dest.exists():
    if plistlib.loads((dest/'Contents/Info.plist').read_bytes()).get('CFBundleIdentifier') != 'com.mhadifilms.onebar':
        raise SystemExit("Another bundle occupies the onebar backup path.")
    shutil.rmtree(dest)
shutil.move(src, dest)
PY
fi
/usr/bin/codesign --verify --strict --verbose=1 "$DEST"
if [[ $# -eq 0 ]]; then /usr/bin/open -g "$DEST"; fi
echo "Installed $DEST"
