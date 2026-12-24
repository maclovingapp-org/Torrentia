#!/usr/bin/env bash
# Regenerates THIRD_PARTY_NOTICES.md from the license files of the pinned dependencies.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/THIRD_PARTY_NOTICES.md"
SPARKLE_LICENSE="$(find "$ROOT/build/DerivedData/SourcePackages/checkouts/Sparkle" -maxdepth 1 -name 'LICENSE' | head -1)"
{
  echo "# Third-Party Notices"
  echo
  echo "Torrentia includes the following third-party software. Each component is used under the license reproduced below."
  echo
  echo "| Component | Version | License | Source |"
  echo "|---|---|---|---|"
  echo "| libtorrent-rasterbar | 2.1.3 (commit 87b77c039e98200e0e7625ddc5bdc55b44c7f2c1) | BSD 3-Clause | https://github.com/arvidn/libtorrent |"
  echo "| OpenSSL | 3.5.10 LTS | Apache License 2.0 | https://github.com/openssl/openssl |"
  echo "| Boost (headers only) | 1.92.0 | Boost Software License 1.0 | https://www.boost.org |"
  echo "| Sparkle | 2.11.1 | MIT (and bundled notices) | https://github.com/sparkle-project/Sparkle |"
  echo
  echo "libtorrent's bundled \`try_signal\` helper is part of the libtorrent source tree and covered by its license. Torrentia statically links libtorrent and OpenSSL into TorrentEngineBridge.framework and does not modify their sources."
  for pair in "libtorrent-rasterbar:$ROOT/Vendor/out/LIBTORRENT_LICENSE.txt" \
              "OpenSSL:$ROOT/Vendor/out/OPENSSL_LICENSE.txt" \
              "Boost:$ROOT/Vendor/out/BOOST_LICENSE.txt" \
              "Sparkle:$SPARKLE_LICENSE"; do
    name="${pair%%:*}"; file="${pair#*:}"
    echo; echo "---"; echo; echo "## $name"; echo; echo '```'
    if [[ -f "$file" ]]; then cat "$file"; else echo "(license file not found at build time: $file)"; fi
    echo '```'
  done
} >"$OUT"
echo "Wrote $OUT"
