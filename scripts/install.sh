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
ROLLBACK="$STAGE/previous"
cleanup_install() {
  if [[ -d "$ROLLBACK" && ! -e "$DEST" ]]; then
    mv "$ROLLBACK" "$DEST" || return 1
    if [[ $# -eq 0 ]]; then /usr/bin/open -g "$DEST"; fi
  fi
  if [[ -e "$ROLLBACK" ]]; then
    echo "Previous installation retained at $ROLLBACK" >&2
  else
    /usr/bin/python3 -c "import sys,shutil;shutil.rmtree(sys.argv[1],ignore_errors=True)" "$STAGE"
  fi
}
trap 'cleanup_install "$@"' EXIT
if [[ -e "$DEST" || -L "$DEST" ]]; then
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
  # A live previous.app can take over onebar's entry in Privacy & Security.
  # Make a verified backup before interrupting the running app.
  /usr/bin/python3 - "$DEST" <<'PY'
import pathlib, plistlib, shutil, subprocess, sys, tempfile, zipfile

source = pathlib.Path(sys.argv[1])
legacy = pathlib.Path("out/previous.app")
backup = pathlib.Path("out/previous.app.zip")
identifier = "com.mhadifilms.onebar"
marker = b"onebar installer backup"
if backup.is_symlink() or legacy.is_symlink():
    raise SystemExit("Refusing to replace a symlink at the backup path.")
if legacy.exists():
    info = plistlib.loads((legacy / "Contents/Info.plist").read_bytes())
    if info.get("CFBundleIdentifier") != identifier:
        raise SystemExit("Another bundle occupies the onebar backup path.")
if backup.exists():
    if not backup.is_file() or not zipfile.is_zipfile(backup):
        raise SystemExit("Another file occupies the onebar archive path.")
    with zipfile.ZipFile(backup) as old:
        if old.comment != marker:
            raise SystemExit("Refusing to overwrite an unrelated archive.")
with tempfile.TemporaryDirectory(dir=backup.parent) as temp:
    archive = pathlib.Path(temp) / backup.name
    subprocess.run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent",
                    source, archive], check=True)
    with zipfile.ZipFile(archive, "a") as new:
        info = plistlib.loads(new.read("onebar.app/Contents/Info.plist"))
        if info.get("CFBundleIdentifier") != identifier or new.testzip() is not None:
            raise SystemExit("Could not verify the onebar backup.")
        new.comment = marker
    archive.replace(backup)
if legacy.exists():
    shutil.rmtree(legacy)
PY
  # Terminate only the installed copy. Other processes and shortcuts remain untouched.
  swift -e 'import AppKit
  let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/onebar.app")
  for app in NSRunningApplication.runningApplications(withBundleIdentifier:"com.mhadifilms.onebar") where app.bundleURL?.standardizedFileURL.path == u.standardizedFileURL.path {
    guard app.terminate() else { exit(1) }
    for _ in 0..<60 where !app.isTerminated { RunLoop.current.run(until:Date().addingTimeInterval(0.05)) }
    if !app.isTerminated { exit(2) }
  }'
  mv "$DEST" "$ROLLBACK"
fi
mv "$STAGE/onebar.app" "$DEST"
if ! /usr/bin/codesign --verify --strict --verbose=1 "$DEST"; then
  mv "$DEST" "$STAGE/onebar.app"
  exit 1
fi
if [[ -d "$ROLLBACK" ]]; then
  /usr/bin/python3 -c 'import shutil,sys;shutil.rmtree(sys.argv[1])' "$ROLLBACK"
fi
if [[ $# -eq 0 ]]; then /usr/bin/open -g "$DEST"; fi
echo "Installed $DEST"
