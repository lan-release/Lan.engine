#!/bin/bash
# Apply the Lan overlay to the pinned Chromium checkout before running gn gen.
set -euo pipefail

if [[ $# -ne 1 || ! -f "$1/chrome/app/chrome_main.cc" ]]; then
  echo "usage: $0 <Chromium src checkout>" >&2
  exit 2
fi
src="$(cd "$1" && pwd -P)"
here="$(cd "$(dirname "$0")" && pwd -P)"
if [[ "$(git -C "$src" rev-parse --show-toplevel)" != "$src" ]]; then
  echo "Expected the root of a Chromium Git checkout at $src" >&2
  exit 1
fi

python3 -I "$here/check-web-contents.py" "$src"
python3 -I "$here/apply-patches.py" "$src"
python3 -I "$here/check-element-checks.py" "$src"

# Only paths supplied by this overlay may be updated or removed. The previous
# list also covers files the project dropped since the last successful apply.
[[ ! -L "$src/lan" ]] || { echo "Expected a directory at $src/lan" >&2; exit 1; }
managed="$(git -C "$src" rev-parse --absolute-git-dir)/lan-engine-native-files"
current="$(mktemp "$managed.XXXXXX")"
trap 'rm -f "$current"' EXIT
(cd "$here/lan" && find . ! -name . -print | LC_ALL=C sort | sed 's,^\.,,;s/[][?*\\]/\\&/g') > "$current"
include=(--include-from="$current")
if [[ -f "$managed" ]]; then
  include+=(--include-from="$managed")
fi
rsync -r --checksum --delete "${include[@]}" --exclude='*' "$here/lan/" "$src/lan/"
if ! cmp -s "$current" "$managed"; then
  mv "$current" "$managed"
fi
copy_if_changed() {
  if ! cmp -s "$1" "$2"; then
    cp "$1" "$2"
  fi
}
copy_if_changed "$here/hooks/lan_engine_hooks.h" "$src/chrome/browser/lan_engine_hooks.h"
copy_if_changed "$here/hooks/lan_debugging_hook.h" "$src/chrome/browser/lan_debugging_hook.h"
copy_if_changed "$here/hooks/lan_extension_install_hook.h" "$src/chrome/browser/lan_extension_install_hook.h"
copy_if_changed "$here/hooks/lan_password_prompt_hook.h" "$src/chrome/browser/lan_password_prompt_hook.h"
copy_if_changed "$here/hooks/lan_permission_hook.h" "$src/chrome/browser/lan_permission_hook.h"
copy_if_changed "$here/branding/BRANDING" "$src/chrome/app/theme/chromium/BRANDING"

# Public checkouts lack Google's Widevine signer. The stub produces no usable signature.
signer="$src/third_party/widevine/scripts/signature_generator.py"
if [[ ! -f "$signer" ]]; then
  mkdir -p "$(dirname "$signer")"
  cp "$here/hooks/widevine_signature_generator.py" "$signer"
fi
