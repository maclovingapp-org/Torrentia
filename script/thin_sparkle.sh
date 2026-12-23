#!/usr/bin/env bash
# Build phase of TorrentiaApp: Torrentia is Apple silicon only, but Sparkle's Swift package ships a
# Universal framework. Strips every slice but arm64 from the embedded Sparkle.framework and re-signs
# its nested code inside out, keeping Sparkle's own entitlements and hardened-runtime flags. The
# Developer ID export re-signs it again with the release identity.
set -euo pipefail

FW="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}/Sparkle.framework"
[ -d "$FW" ] || exit 0

thinned=0
while IFS= read -r -d '' f; do
  file -b "$f" | grep -q 'Mach-O universal' || continue
  lipo "$f" -thin arm64 -output "$f.arm64" && mv "$f.arm64" "$f"
  thinned=1
done < <(find "$FW/Versions/B" -type f -print0)
[ "$thinned" = 1 ] || exit 0

IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[ -n "$IDENTITY" ] || IDENTITY=-
sign() {
  # shellcheck disable=SC2086
  codesign --force --sign "$IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} \
    --preserve-metadata=identifier,entitlements,requirements,flags,runtime "$1"
}
for xpc in "$FW"/Versions/B/XPCServices/*.xpc; do sign "$xpc"; done
sign "$FW/Versions/B/Updater.app"
sign "$FW/Versions/B/Autoupdate"
sign "$FW"
