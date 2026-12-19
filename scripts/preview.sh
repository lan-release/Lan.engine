#!/bin/bash
# Build a small native host and run it on its own disposable Chromium profile.
set -euo pipefail
if [ "$#" -ne 3 ]; then
  echo "Usage: $0 smoke|preview /path/to/Lan\ Framework.framework work-directory" >&2
  exit 2
fi
mode="$1"
case "$mode" in smoke|preview) ;; *) echo "Expected smoke or preview" >&2; exit 2 ;; esac
case "$2" in /*) ;; *) echo "The framework path must be absolute" >&2; exit 2 ;; esac
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
framework="$(cd "$2" && pwd -P)"
name='Lan Framework'
plist="$framework/Resources/Info.plist"
if [ "$(basename "$framework")" != "$name.framework" ] || [ ! -f "$plist" ] ||
   [ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" != com.elonehoo.lan.engine.framework ]; then
  echo "Expected a native Lan.engine framework at $framework" >&2
  exit 1
fi
arch="$(lipo -archs "$framework/$name")"
case "$arch" in arm64|x86_64) ;; *) echo "Expected one macOS architecture, got $arch" >&2; exit 1 ;; esac
mkdir -p "$3"
work="$(cd "$3" && pwd -P)"
stage="$(mktemp -d "$work/.preview.XXXXXX")"
cleanup() {
  if [ "$?" -ne 0 ] && [ -f "$stage/profile/chromium.log" ] &&
      cp "$stage/profile/chromium.log" "$work/preview-error.log"; then
    echo "Chromium log: $work/preview-error.log" >&2
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
app="$stage/LanEnginePreview.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources" "$app/Frameworks" "$stage/profile"
ditto "$framework" "$app/Frameworks/$name.framework"
cp "$repo/examples/preview/index.html" "$app/Resources/index.html"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>LanEnginePreview</string>
<key>CFBundleIdentifier</key><string>com.elonehoo.lan.engine.preview</string>
<key>CFBundleName</key><string>Lan.engine</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>NSPrincipalClass</key><string>LanApplication</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
xcrun --sdk macosx clang -arch "$arch" -mmacosx-version-min=14.0 -fobjc-arc \
  -I "$repo/chromium/lan" "$repo/examples/preview/main.m" -framework Cocoa -lsqlite3 \
  -F "$app/Frameworks" -framework "$name" -o "$app/MacOS/LanEnginePreview"
codesign --force --sign - "$stage/LanEnginePreview.app"
LAN_PREVIEW_MODE="$mode" LAN_PREVIEW_PROFILE="$stage/profile" LAN_PREVIEW_SCREENSHOT="$work/preview.png" \
  "$app/MacOS/LanEnginePreview" --disable-background-networking
