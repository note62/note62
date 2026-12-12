#!/bin/sh
# Moves sqlite.env to the newest SQLite release (or the one given, e.g. `update.sh 3.55.0`).
#
# Reads the release list on https://sqlite.org/download.html, downloads the amalgamation, checks it against the
# SHA3-256 that sqlite.org publishes there and writes the version, URL and checksum into sqlite.env. Review the
# diff, build the image (docs/13-headless.md) and open a pull request. Needs curl, unzip and openssl 3.x.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
want=${1:-}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 https://sqlite.org/download.html --output "$work/download.html"
# The page lists the files as CSV comments: PRODUCT,<version>,<path>,<size>,<sha3-256>
line=$(grep -E '^PRODUCT,[0-9.]+,[0-9]{4}/sqlite-amalgamation-[0-9]+\.zip,' "$work/download.html" |
  if [ -n "$want" ]; then grep -F "PRODUCT,$want,"; else cat; fi | head -n 1)
if [ -z "$line" ]; then
  echo "No amalgamation ${want:+$want }found on https://sqlite.org/download.html" >&2
  exit 1
fi
version=$(echo "$line" | cut -d, -f2)
path=$(echo "$line" | cut -d, -f3)
published=$(echo "$line" | cut -d, -f5)

curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 "https://www.sqlite.org/$path" --output "$work/sqlite.zip"
actual=$(openssl dgst -sha3-256 "$work/sqlite.zip" | sed 's/^.*= *//')
if [ "$actual" != "$published" ]; then
  echo "Checksum mismatch: sqlite.org publishes $published, the download has $actual" >&2
  exit 1
fi

cat > "$here/sqlite.env" <<ENV
# The SQLite that note62d is built with in the Docker image (docs/11-distribuce.md, "SQLite v note62d").
# Read by build.sh, by the Dockerfile and by CI. Change it only with update.sh, which checks the download.
SQLITE_VERSION=$version
SQLITE_URL=https://www.sqlite.org/$path
# SHA3-256 of the zip, as published on https://sqlite.org/download.html.
SQLITE_SHA3_256=$published
ENV
echo "sqlite.env now pins SQLite $version"
