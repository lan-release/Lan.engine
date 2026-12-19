#!/bin/bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
source "$repo/chromium.pin"
cache="${LAN_ENGINE_CACHE:-$HOME/Library/Caches/Lan.engine}"
case "$cache" in /*) ;; *) cache="$PWD/$cache" ;; esac
root="${CHROMIUM_ROOT:-$cache/chromium-$CHROMIUM_VERSION.noindex}"
case "$root" in /*) ;; *) root="$PWD/$root" ;; esac
depot="$cache/depot_tools-$DEPOT_TOOLS_REVISION"
src="$root/src"
arch="${ENGINE_ARCH:-$(uname -m)}"
case "$arch" in
  arm64) macho_arch=arm64 ;;
  x64|x86_64) arch=x64; macho_arch=x86_64 ;;
  *) echo "Unsupported Mac architecture: $arch" >&2; exit 2 ;;
esac
out="out/Lan_$arch"
app="$src/$out/Lan.app"
framework="$app/Contents/Frameworks/Lan Framework.framework"
export PATH="$depot:$PATH" DEPOT_TOOLS_UPDATE=0
export CIPD_CACHE_DIR="${CIPD_CACHE_DIR:-$cache/cipd}"
export VPYTHON_VIRTUALENV_ROOT="${VPYTHON_VIRTUALENV_ROOT:-$cache/vpython}"

fail() { echo "$*" >&2; exit 1; }

# Fetch a single ref, including on the first checkout. The tag must identify the
# recorded commit before any overlay files are applied.
checkout() {
  local dir="$1" url="$2" ref="$3" rev="$4"
  if [ ! -d "$dir/.git" ]; then
    mkdir -p "$dir"
    [ -z "$(ls -A "$dir")" ] || fail "Expected an empty checkout directory: $dir"
    git init --quiet "$dir"
  fi
  if ! git -C "$dir" remote get-url origin >/dev/null 2>&1; then
    git -C "$dir" remote add origin "$url"
  fi
  if ! git -C "$dir" cat-file -e "$rev^{commit}" 2>/dev/null; then
    git -C "$dir" -c protocol.version=2 fetch --depth=1 --no-tags "$url" "$ref"
    [ "$(git -C "$dir" rev-parse 'FETCH_HEAD^{commit}')" = "$rev" ] ||
      fail "Upstream $ref does not match the pinned commit $rev"
  fi
  if [ "$(git -C "$dir" rev-parse --verify HEAD 2>/dev/null || true)" != "$rev" ]; then
    git -C "$dir" -c advice.detachedHead=false checkout --detach "$rev"
  fi
}

prepare_tools() {
  checkout "$depot" https://chromium.googlesource.com/chromium/tools/depot_tools.git \
    "$DEPOT_TOOLS_REVISION" "$DEPOT_TOOLS_REVISION"
  if ! "$depot/python-bin/python3" --version >/dev/null 2>&1; then
    "$depot/ensure_bootstrap"
    "$depot/python-bin/python3" --version
  fi
}

sync_sources() {
  mkdir -p "$root"
  if [ -f "$root/.gclient" ]; then
    cmp -s "$repo/scripts/gclient.config" "$root/.gclient" ||
      fail "A different .gclient exists at $root. Set CHROMIUM_ROOT to a dedicated directory."
  else
    cp "$repo/scripts/gclient.config" "$root/.gclient"
  fi
  checkout "$src" https://chromium.googlesource.com/chromium/src.git \
    "refs/tags/$CHROMIUM_VERSION" "$CHROMIUM_REVISION"
  rm -f "$root/.lan-engine-sync"
  # The solution is unmanaged. Let gclient read DEPS from this exact HEAD so
  # syncing again also works with the previously applied patches in the tree.
  (cd "$root" && gclient sync --no-history --nohooks && gclient runhooks)
  require_revision
  cp "$repo/chromium.pin" "$root/.lan-engine-sync"
}

require_revision() {
  [ -d "$src/.git" ] && [ "$(git -C "$src" rev-parse HEAD)" = "$CHROMIUM_REVISION" ] ||
    fail "Expected Chromium $CHROMIUM_VERSION ($CHROMIUM_REVISION) at $src. Run make sync."
}

apply_sources() {
  require_revision
  "$repo/chromium/apply.sh" "$src"
}

security_manifest() {
  local operation="$1"
  shift
  python3 -I "$repo/scripts/security-manifest.py" "$operation" "$src" "$framework/Lan Framework" \
    "$src/$out/.lan-security-build.json" "$CHROMIUM_VERSION" "$CHROMIUM_REVISION" "$@"
}

build() {
  if ! cmp -s "$repo/chromium.pin" "$root/.lan-engine-sync"; then
    sync_sources
  fi
  apply_sources
  local args
  args="$(cat "$repo/scripts/args.gn")
target_cpu = \"$arch\""
  (cd "$src" && gn gen "$out" --args="$args" && nice -n 10 autoninja -C "$out" chrome)
  verify
  security_manifest build
}

verify() {
  local plist="$framework/Resources/Info.plist" bin="$framework/Lan Framework"
  [ -f "$bin" ] && [ -f "$plist" ] || fail "Missing $framework. Run make build."
  [ "$(plutil -extract CFBundleIdentifier raw "$plist")" = com.elonehoo.lan.engine.framework ] ||
    fail "Unexpected framework identifier in $plist"
  [ "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "$CHROMIUM_VERSION" ] ||
    fail "Expected Chromium $CHROMIUM_VERSION in $plist"
  local revision
  revision="$(plutil -extract SCMRevision raw "$plist")"
  [ "${revision%%-*}" = "$CHROMIUM_REVISION" ] || fail "Unexpected Chromium source revision: $revision"
  [ -x "$app/Contents/MacOS/Lan" ] || fail "Missing the Lan browser executable in $app"
  [ "$(readlink "$framework/Versions/Current")" = "$CHROMIUM_VERSION" ] ||
    fail "Missing the link to the pinned framework version"
  [ -d "$framework/Versions/$CHROMIUM_VERSION" ] && [ ! -L "$framework/Versions/$CHROMIUM_VERSION" ] ||
    fail "Missing the pinned framework version directory"
  local extra_versions
  extra_versions="$(find "$framework/Versions" -mindepth 1 -maxdepth 1 ! -name "$CHROMIUM_VERSION" ! -name Current -print)"
  [ -z "$extra_versions" ] || fail "Unexpected framework versions or entries: $extra_versions"
  local install_name="@executable_path/../Frameworks/Lan Framework.framework/Versions/$CHROMIUM_VERSION/Lan Framework"
  otool -D "$bin" | grep -Fx -- "$install_name" >/dev/null || fail "Unexpected Mach-O install name for $bin"
  lipo "$app/Contents/MacOS/Lan" -verify_arch "$macho_arch"
  lipo "$bin" -verify_arch "$macho_arch"
  lipo "$framework/Versions/Current/Libraries/libaperitif.dylib" -verify_arch "$macho_arch"
  local helper suffix executable
  for suffix in '' ' (GPU)' ' (Renderer)' ' (Alerts)' ' (Aperitif)' ' (Aperitif GPU)' ' (Aperitif Renderer)' ' (Aperitif Alerts)'; do
    helper="Lan Helper$suffix"
    executable="$framework/Versions/Current/Helpers/$helper.app/Contents/MacOS/$helper"
    [ -x "$executable" ] || fail "Missing $executable"
    lipo "$executable" -verify_arch "$macho_arch"
  done
  local resource
  for resource in icudtl.dat resources.pak "v8_context_snapshot.$macho_arch.bin"; do
    [ -s "$framework/Resources/$resource" ] || fail "Missing the runtime resource $resource"
  done
  local symbols class
  symbols="$(nm -gjU "$bin")"
  local exports=(_ChromeAppModeStart_v8 _ChromeMain _ChromeWebAppShortcutCopierMain _LanEngineMain)
  for class in LanApplication LanBrowser LanEngineRuntime LanDownloadInfo LanSSLStatus; do
    exports+=("_OBJC_CLASS_\$_$class" "_OBJC_METACLASS_\$_$class")
  done
  diff -u <(printf '%s\n' "${exports[@]}" | LC_ALL=C sort) <(LC_ALL=C sort <<< "$symbols") ||
    fail "The framework's public symbols differ from the expected Chromium and Lan interfaces"
  echo "Lan Framework · Chromium $CHROMIUM_VERSION · $macho_arch"
  echo "$framework"
}

run_preview() {
  verify
  local work="$cache/preview/$CHROMIUM_VERSION/$arch"
  "$repo/scripts/preview.sh" "$1" "$framework" "$work"
  if [ "$1" = smoke ]; then
    local image="$repo/dist/preview/lan-engine-$CHROMIUM_VERSION-$arch.png"
    mkdir -p "$(dirname "$image")"
    cp "$work/preview.png" "$image"
    echo "$image"
  fi
}

package() (
  set -e
  verify
  local dist="$repo/dist" name="lan_framework_${CHROMIUM_VERSION}_${arch}.tar.xz"
  mkdir -p "$dist"
  local work
  work="$(mktemp -d "$dist/.package.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  mkdir "$work/licenses"
  cp "$repo/LICENSE" "$work/licenses/Lan.engine.txt"
  cp "$repo/chromium/lan/NOTICES.txt" "$work/licenses/NOTICES.txt"
  cp "$repo/licenses/Chromium.txt" "$work/licenses/Chromium.txt"
  cp "$repo/chromium/patches/ungoogled/LICENSE" "$work/licenses/ungoogled-chromium.txt"
  COPYFILE_DISABLE=1 tar -cJf "$work/$name" -C "$(dirname "$framework")" "Lan Framework.framework" \
    -C "$work" licenses
  security_manifest package "$work/$name"
  (cd "$work" && shasum -a 256 "$name" > "$name.sha256")
  mv "$work/$name" "$work/$name.sha256" "$work/$name.security.json" "$dist/"
  echo "$dist/$name"
)

case "${1:-help}" in
  sync) prepare_tools; sync_sources ;;
  apply) apply_sources ;;
  build) prepare_tools; build ;;
  verify) verify ;;
  smoke|preview) run_preview "$1" ;;
  package) package ;;
  output-dir) echo "$src/$out" ;;
  *) echo "Usage: $0 sync|apply|build|verify|smoke|package|preview|output-dir" >&2; exit 2 ;;
esac
