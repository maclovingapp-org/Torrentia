#!/usr/bin/env bash
# Builds Torrentia's pinned native dependencies into Vendor/out.
#
#   libtorrent-rasterbar 2.1.3  (git tag v2.1.3, commit 87b77c039e98200e0e7625ddc5bdc55b44c7f2c1)
#   OpenSSL 3.5.10 LTS            (TLS for HTTPS trackers, SSL torrents, web seeds)
#   Boost 1.92.0 headers only    (libtorrent uses header-only Boost.Asio/System)
#
# Everything is compiled as static, arm64, macOS 26.0 minimum, and linked only into
# TorrentEngineBridge.framework. The script is idempotent: a stamp file records the
# exact inputs and the build is skipped when nothing changed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/Vendor"
SRC="$VENDOR/src"
OUT="$VENDOR/out"
WORK="$VENDOR/work"

LT_VERSION="2.1.3"
LT_TAG="v2.1.3"
LT_COMMIT="87b77c039e98200e0e7625ddc5bdc55b44c7f2c1"
OPENSSL_VERSION="3.5.10"
BOOST_VERSION="1.92.0"
MACOS_MIN="26.0"
ARCH="arm64"

STAMP_VALUE="lt=$LT_COMMIT openssl=$OPENSSL_VERSION boost=$BOOST_VERSION min=$MACOS_MIN arch=$ARCH rev=4 webtorrent=off"
STAMP="$OUT/.stamp"

# Finished builds are kept in a per-user cache keyed by the inputs, so a fresh clone (the Macloving
# release script builds one) restores them in seconds instead of compiling for minutes.
CACHE="${TORRENTIA_DEPS_CACHE:-$HOME/Library/Caches/Torrentia/deps}/$(printf '%s' "$STAMP_VALUE" | shasum -a 256 | cut -c1-16)"
save_cache() {
  [[ -f "$CACHE/.stamp" ]] && return 0
  rm -rf "$CACHE.part" && mkdir -p "$(dirname "$CACHE")"
  ditto "$OUT" "$CACHE.part" && mv "$CACHE.part" "$CACHE"
}

if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$STAMP_VALUE" && -f "$OUT/lib/libtorrent-rasterbar.a" ]]; then
  echo "[deps] up to date ($STAMP_VALUE)"
  save_cache
  exit 0
fi
if [[ -f "$CACHE/.stamp" && "$(cat "$CACHE/.stamp")" == "$STAMP_VALUE" && -f "$CACHE/lib/libtorrent-rasterbar.a" ]]; then
  rm -rf "$OUT" && mkdir -p "$(dirname "$OUT")"
  ditto "$CACHE" "$OUT"
  echo "[deps] restored from $CACHE"
  exit 0
fi

command -v cmake >/dev/null || { echo "cmake is required: brew install cmake ninja" >&2; exit 1; }
command -v ninja >/dev/null || { echo "ninja is required: brew install cmake ninja" >&2; exit 1; }

# The pinned inputs changed (or nothing is built yet): start clean, so a library built from an
# older version is never mistaken for the current one below.
rm -rf "$OUT"
mkdir -p "$SRC" "$OUT" "$WORK"
JOBS="$(sysctl -n hw.ncpu)"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
export MACOSX_DEPLOYMENT_TARGET="$MACOS_MIN"
export SOURCE_DATE_EPOCH=1767225600   # 2026-01-01, deterministic archive metadata

fetch() { # url dest sha256
  local url="$1" dest="$2" sum="$3"
  if [[ ! -f "$dest" ]]; then
    echo "[deps] downloading $(basename "$dest")"
    curl -fL --retry 3 -o "$dest.part" "$url"
    mv "$dest.part" "$dest"
  fi
  if [[ -n "$sum" ]]; then
    echo "$sum  $dest" | shasum -a 256 -c - >/dev/null || { echo "checksum mismatch for $dest" >&2; exit 1; }
  fi
}

# ---------------------------------------------------------------- Boost headers
BOOST_TAR="$SRC/boost-$BOOST_VERSION-b2-nodocs.tar.xz"
fetch "https://github.com/boostorg/boost/releases/download/boost-$BOOST_VERSION/boost-$BOOST_VERSION-b2-nodocs.tar.xz" \
      "$BOOST_TAR" "$(cat "$VENDOR/checksums/boost.sha256" 2>/dev/null || true)"
if [[ ! -d "$WORK/boost-$BOOST_VERSION/boost" ]]; then
  echo "[deps] extracting boost headers"
  rm -rf "$WORK/boost-$BOOST_VERSION"
  tar -xJf "$BOOST_TAR" -C "$WORK" "boost-$BOOST_VERSION/boost" "boost-$BOOST_VERSION/LICENSE_1_0.txt"
fi

# ---------------------------------------------------------------- OpenSSL
OSSL_TAR="$SRC/openssl-$OPENSSL_VERSION.tar.gz"
fetch "https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/openssl-$OPENSSL_VERSION.tar.gz" \
      "$OSSL_TAR" "$(cat "$VENDOR/checksums/openssl.sha256" 2>/dev/null || true)"
if [[ ! -f "$OUT/lib/libssl.a" ]]; then
  echo "[deps] building OpenSSL $OPENSSL_VERSION"
  rm -rf "$WORK/openssl-$OPENSSL_VERSION"
  tar -xzf "$OSSL_TAR" -C "$WORK"
  pushd "$WORK/openssl-$OPENSSL_VERSION" >/dev/null
  ./Configure darwin64-arm64-cc no-shared no-tests no-docs no-apps no-module no-engine no-legacy \
    no-ssl3 no-comp no-dso --prefix="$OUT" --libdir=lib \
    -mmacosx-version-min="$MACOS_MIN" -isysroot "$SDK" >/dev/null
  make -j"$JOBS" build_libs >/dev/null
  make install_dev >/dev/null
  cp LICENSE.txt "$OUT/OPENSSL_LICENSE.txt"
  popd >/dev/null
fi

# ---------------------------------------------------------------- libtorrent
LT_SRC="$SRC/libtorrent"
if [[ -d "$LT_SRC/.git" && "$(git -C "$LT_SRC" rev-parse HEAD)" != "$LT_COMMIT" ]]; then
  echo "[deps] replacing the libtorrent checkout of another version"
  rm -rf "$LT_SRC"
fi
if [[ ! -d "$LT_SRC/.git" ]]; then
  echo "[deps] cloning libtorrent $LT_TAG"
  git clone --quiet --depth 1 --branch "$LT_TAG" --recurse-submodules --shallow-submodules \
    https://github.com/arvidn/libtorrent.git "$LT_SRC"
fi
HEAD_COMMIT="$(git -C "$LT_SRC" rev-parse HEAD)"
if [[ "$HEAD_COMMIT" != "$LT_COMMIT" ]]; then
  echo "libtorrent checkout is $HEAD_COMMIT, expected pinned $LT_COMMIT" >&2
  exit 1
fi

# Local patches (none at present). Any future patch lives in Vendor/patches and is applied here.
if compgen -G "$VENDOR/patches/*.patch" >/dev/null; then
  for p in "$VENDOR"/patches/*.patch; do git -C "$LT_SRC" apply --check "$p" 2>/dev/null && git -C "$LT_SRC" apply "$p"; done
fi

echo "[deps] building libtorrent-rasterbar $LT_VERSION"
rm -rf "$WORK/lt-build"
cmake -S "$LT_SRC" -B "$WORK/lt-build" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_MIN" \
  -DCMAKE_OSX_SYSROOT="$SDK" \
  -DCMAKE_INSTALL_PREFIX="$OUT" \
  -DCMAKE_CXX_STANDARD=17 \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DCMAKE_CXX_VISIBILITY_PRESET=hidden \
  -DCMAKE_VISIBILITY_INLINES_HIDDEN=ON \
  -DBUILD_SHARED_LIBS=OFF \
  -Ddeprecated-functions=OFF \
  -Dencryption=ON \
  -Ddht=ON \
  -Di2p=OFF \
  -Dwebtorrent=OFF \
  -Dlogging=ON \
  -Dbuild_tests=OFF \
  -Dbuild_examples=OFF \
  -Dbuild_tools=OFF \
  -Dpython-bindings=OFF \
  -DBoost_INCLUDE_DIR="$WORK/boost-$BOOST_VERSION" \
  -DBoost_NO_SYSTEM_PATHS=ON \
  -DOPENSSL_ROOT_DIR="$OUT" \
  -DOPENSSL_USE_STATIC_LIBS=ON \
  -DCMAKE_PREFIX_PATH="$OUT" >"$WORK/lt-configure.log" 2>&1 || { tail -40 "$WORK/lt-configure.log"; exit 1; }
cmake --build "$WORK/lt-build" -j"$JOBS" >"$WORK/lt-build.log" 2>&1 || { tail -60 "$WORK/lt-build.log"; exit 1; }
cmake --install "$WORK/lt-build" >/dev/null

# Boost headers are needed by libtorrent's public headers, which the bridge includes privately.
rm -rf "$OUT/include/boost"
cp -R "$WORK/boost-$BOOST_VERSION/boost" "$OUT/include/boost"
cp "$WORK/boost-$BOOST_VERSION/LICENSE_1_0.txt" "$OUT/BOOST_LICENSE.txt"
cp "$LT_SRC/COPYING" "$OUT/LIBTORRENT_LICENSE.txt"
grep -E "TORRENT_[A-Z_]+|BOOST_[A-Z_]+" "$WORK/lt-build/build.ninja" | grep -oE "\-D[A-Z_]+(=[^ ]*)?" | sort -u > "$OUT/lt-defines.txt" || true

echo "$STAMP_VALUE" > "$STAMP"
save_cache
echo "[deps] done -> $OUT"
