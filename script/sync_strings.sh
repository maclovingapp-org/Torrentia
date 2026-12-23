#!/usr/bin/env bash
# Regenerates Resources/Localizable.xcstrings from the strings the compiler extracted from
# every production module (String(localized:), Text, LocalizedStringKey). Run after a build.
# Framework strings are included because String(localized:) resolves against the app bundle.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED="${1:-$ROOT/build/DerivedData}"
CATALOG="$ROOT/Resources/Localizable.xcstrings"
[[ -f "$CATALOG" ]] || printf '{\n  "sourceLanguage" : "en",\n  "strings" : {\n\n  },\n  "version" : "1.0"\n}\n' > "$CATALOG"
files=()
while IFS= read -r f; do files+=(--stringsdata "$f"); done < <(
  find "$DERIVED/Build/Intermediates.noindex" -name '*.stringsdata' \
    \( -path '*/TorrentiaApp.build/*' -o -path '*/TorrentiaDomain.build/*' -o -path '*/TorrentiaEngine.build/*' \
       -o -path '*/TorrentiaPersistence.build/*' -o -path '*/TorrentiaRemote.build/*' \) )
[[ ${#files[@]} -gt 0 ]] || { echo "No .stringsdata found; build first." >&2; exit 1; }
xcrun xcstringstool sync "$CATALOG" "${files[@]}"
echo "$(xcrun xcstringstool print "$CATALOG" | grep -c . ) keys in $(basename "$CATALOG")"
