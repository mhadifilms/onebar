#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/fetch-models.sh
swift build --build-system native -c release \
  -Xswiftc -file-prefix-map -Xswiftc "$PWD=." \
  -Xswiftc -debug-prefix-map -Xswiftc "$PWD=." -Xswiftc -gnone
mkdir -p out
destination="$PWD/out/onebar.app"
stage=$(mktemp -d "$PWD/out/.onebar-build.XXXXXX")
trap 'if [[ -d "$stage/previous.app" && ! -e "$destination" ]]; then mv "$stage/previous.app" "$destination"; fi
      if [[ -e "$destination" || ! -e "$stage/previous.app" ]]; then /bin/rm -rf "$stage"; fi' EXIT
app="$stage/onebar.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"
cp -X .build/release/onebar "$app/Contents/MacOS/onebar"
/usr/bin/strip -x "$app/Contents/MacOS/onebar"
cp -X Resources/Info.plist "$app/Contents/Info.plist"
# Package exactly the resources verified by fetch-models.sh, never a local cache.
while read -r hash file; do
  [[ "$file" = Resources/Models/* || "$file" = Resources/Unicode/* ]] || exit 1
  [[ "$file" != *..* && ! -L "$file" && -f "$file" ]] || exit 1
  mkdir -p "$app/Contents/$(dirname "$file")"
  cp -X "$file" "$app/Contents/$file"
done < Resources/MODELS.sha256
cp -X LICENSE THIRD_PARTY_NOTICES.md "$resources/"
swift scripts/Icon.swift "$stage/onebar.iconset"
/usr/bin/iconutil -c icns -o "$resources/onebar.icns" "$stage/onebar.iconset"
identity="${ONEBAR_IDENTITY:--}"
timestamp=--timestamp=none
if [[ "${ONEBAR_DISTRIBUTION:-0}" == 1 ]]; then
  [[ "$identity" != - ]] || { echo "Set ONEBAR_IDENTITY to a Developer ID Application certificate." >&2; exit 1; }
  timestamp=--timestamp
fi
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --options runtime "$timestamp" --sign "$identity" "$app"
/usr/bin/codesign --verify --strict --verbose=1 "$app"
if [[ -e "$destination" || -L "$destination" ]]; then
  [[ ! -L "$destination" && "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")" == com.mhadifilms.onebar ]] || {
    echo "Refusing to replace an unrelated app at $destination" >&2
    exit 1
  }
  mv "$destination" "$stage/previous.app"
fi
mv "$app" "$destination"
printf '%s\n' "$destination"
