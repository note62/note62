#!/bin/sh
# Builds libgit2 as a static, offline-only XCFramework for macOS (issue #592, docs/11-distribuce.md).
#
#   scripts/build-libgit2.sh          builds Packages/GitKit/Vendor/Clibgit2.xcframework unless it is current
#   scripts/build-libgit2.sh --force  rebuilds it
#
# The sources are downloaded from the official project repository (github.com/libgit2/libgit2) at a fixed tag and
# checked against a pinned SHA-256 before anything is unpacked. Network parts of libgit2 (HTTPS, SSH, NTLM) are
# switched off: the app only reads local repositories, so there is no OpenSSL or libssh2 in the result.
# To update: change VERSION and SHA256 (sha256 of the tag tarball, check it twice), run with --force, update the
# version in docs/11-distribuce.md.
set -eu

VERSION=1.9.8
SHA256=392a850a06ae1810364c0bbdf0c7c25c969a0b9191455a44c256b8c65d4fa4ff
URL="https://github.com/libgit2/libgit2/archive/refs/tags/v${VERSION}.tar.gz"
DEPLOYMENT_TARGET=26.0

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/Packages/GitKit/Vendor"
XCFRAMEWORK="$OUT/Clibgit2.xcframework"
WORK="$ROOT/.build/libgit2"
STAMP="$OUT/.built"
# The script itself is part of the recipe: changing a flag has to rebuild.
RECIPE="$VERSION $SHA256 $DEPLOYMENT_TARGET $(shasum -a 256 "$0" | cut -d' ' -f1) $(shasum -a 256 "$ROOT/Packages/GitKit/Support/module.modulemap" | cut -d' ' -f1)"

if [ "${1:-}" != "--force" ] && [ -d "$XCFRAMEWORK" ] && [ "$(cat "$STAMP" 2>/dev/null)" = "$RECIPE" ]; then
  echo "libgit2 ${VERSION}: up to date"
  exit 0
fi

command -v cmake >/dev/null || { echo "cmake is missing (brew install cmake)" >&2; exit 1; }
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

mkdir -p "$WORK"
TARBALL="$WORK/libgit2-${VERSION}.tar.gz"
if [ ! -f "$TARBALL" ] || [ "$(shasum -a 256 "$TARBALL" | cut -d' ' -f1)" != "$SHA256" ]; then
  curl -fsSL --retry 3 -o "$TARBALL" "$URL"
fi
actual=$(shasum -a 256 "$TARBALL" | cut -d' ' -f1)
if [ "$actual" != "$SHA256" ]; then
  echo "libgit2 ${VERSION}: SHA-256 mismatch (expected $SHA256, got $actual)" >&2
  rm -f "$TARBALL"
  exit 1
fi

SRC="$WORK/src"
rm -rf "$SRC" "$WORK/build" "$WORK/install"
mkdir -p "$SRC"
tar -xzf "$TARBALL" -C "$SRC" --strip-components 1

cmake -S "$SRC" -B "$WORK/build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$WORK/install" \
  -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
  -DCMAKE_IGNORE_PREFIX_PATH="/opt/local;/opt/homebrew;/usr/local" \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_TESTS=OFF -DBUILD_CLI=OFF -DBUILD_EXAMPLES=OFF -DBUILD_FUZZERS=OFF \
  -DUSE_HTTPS=OFF -DUSE_SSH=OFF -DUSE_NTLMCLIENT=OFF -DUSE_GSSAPI=OFF \
  -DUSE_SHA1=CollisionDetection -DUSE_SHA256=builtin \
  -DUSE_BUNDLED_ZLIB=ON -DREGEX_BACKEND=builtin \
  -DUSE_THREADS=ON -DUSE_NSEC=ON
cmake --build "$WORK/build" --config Release -j "$(sysctl -n hw.ncpu)"
cmake --install "$WORK/build" >/dev/null

# One archive: libgit2 plus the bundled dependencies (xdiff, zlib, llhttp, pcre) it was linked from.
LIBS=$(find "$WORK/build" -name '*.a' -not -path '*/CMakeFiles/*' | tr '\n' ' ')
[ -n "$LIBS" ] || { echo "no static library found" >&2; exit 1; }
mkdir -p "$WORK/merged"
# shellcheck disable=SC2086
libtool -static -o "$WORK/merged/libgit2.a" $LIBS 2>/dev/null

# Hermetic build: nothing from MacPorts or Homebrew (a foreign iconv.h would reference libiconv symbols the system
# does not have), and none of the network libraries.
foreign=$(nm -u "$WORK/merged/libgit2.a" 2>/dev/null | grep -E '^ *_(libiconv|SSL_|EVP_|ssh_|libssh2_|gss_)' | sort -u || true)
if [ -n "$foreign" ]; then
  echo "libgit2 needs symbols the system does not provide:" >&2
  echo "$foreign" >&2
  exit 1
fi

rm -rf "$WORK/headers"
mkdir -p "$WORK/headers"
cp -R "$WORK/install/include/"* "$WORK/headers/"
cp "$ROOT/Packages/GitKit/Support/module.modulemap" "$WORK/headers/module.modulemap"

rm -rf "$XCFRAMEWORK"
mkdir -p "$OUT"
xcodebuild -create-xcframework -library "$WORK/merged/libgit2.a" -headers "$WORK/headers" -output "$XCFRAMEWORK"
printf '%s' "$RECIPE" >"$STAMP"
echo "libgit2 ${VERSION}: built $XCFRAMEWORK"
