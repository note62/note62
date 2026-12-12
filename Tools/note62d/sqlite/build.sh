#!/bin/sh
# Builds the SQLite amalgamation pinned in sqlite.env into a static library:
#
#   Tools/note62d/sqlite/build.sh <prefix>      ->  <prefix>/include/sqlite3.h, <prefix>/lib/libsqlite3.a
#
# GRDB links "-lsqlite3" and reads <sqlite3.h> (its GRDBSQLite system library module), so this library and header
# replace the system SQLite without a change to GRDB or to our packages:
#
#   swift build -Xcc -I<prefix>/include -Xlinker -L<prefix>/lib ...
#
# Linux only in practice: on Apple platforms GRDB uses the SQLite of the system SDK. Needs curl, unzip, openssl
# (3.x, for SHA3-256) and a C compiler (CC, default cc). The source is public domain (https://sqlite.org/copyright.html).
set -eu

if [ $# -ne 1 ]; then
  echo "usage: $0 <prefix>" >&2
  exit 64
fi
prefix=$1
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=sqlite.env
. "$here/sqlite.env"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 "$SQLITE_URL" --output "$work/sqlite.zip"
actual=$(openssl dgst -sha3-256 "$work/sqlite.zip" | sed 's/^.*= *//')
if [ "$actual" != "$SQLITE_SHA3_256" ]; then
  echo "SQLite $SQLITE_VERSION: checksum mismatch (expected $SQLITE_SHA3_256, got $actual)" >&2
  exit 1
fi
unzip -q -j "$work/sqlite.zip" '*/sqlite3.c' '*/sqlite3.h' -d "$work"

# Flags: FTS5 (the full text index), serialized threading (GRDB uses several connections), no loadable
# extensions (nothing needs them and they are an attack surface). Everything else stays at the SQLite defaults.
# -fPIC: the library is linked into a position independent executable.
"${CC:-cc}" -O2 -fPIC -DNDEBUG \
  -DSQLITE_ENABLE_FTS5 \
  -DSQLITE_THREADSAFE=1 \
  -DSQLITE_OMIT_LOAD_EXTENSION \
  -c "$work/sqlite3.c" -o "$work/sqlite3.o"
mkdir -p "$prefix/include" "$prefix/lib"
ar rcs "$prefix/lib/libsqlite3.a" "$work/sqlite3.o"
cp "$work/sqlite3.h" "$prefix/include/sqlite3.h"
echo "SQLite $SQLITE_VERSION built into $prefix"
