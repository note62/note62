#!/bin/sh
# Smoke test of the note62d Docker image (CI on pull requests and the publication of the image):
#
#   scripts/note62d-image-smoke.sh <image>
#
# The image prints the pinned SQLite, has every shared library it needs and no system SQLite, and becomes healthy
# on an empty folder opened with allow_init. The token is made up for this run. Needs docker (or podman as `docker`).
set -eu
image=${1:?usage: $0 <image>}
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=../Tools/note62d/sqlite/sqlite.env
. "$here/../Tools/note62d/sqlite/sqlite.env"
name=note62d-smoke-$$
work=$(mktemp -d)
cleanup() {
  docker rm -f "$name" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

docker run --rm "$image" --version
docker run --rm "$image" --check-sqlite | tee "$work/check.txt"
grep -q "^SQLite $SQLITE_VERSION " "$work/check.txt"
docker run --rm --entrypoint ldd "$image" /usr/local/bin/note62d | tee "$work/ldd.txt"
if grep -Ei 'not found|sqlite' "$work/ldd.txt"; then
  echo "::error::note62d misses a shared library or needs a system SQLite"
  exit 1
fi

docker run -d --name "$name" -e NOTE62D_ALLOW_INIT=true -e NOTE62D_TOKENS="smoke:read:$(openssl rand -hex 24)" "$image" >/dev/null
for i in $(seq 1 60); do
  status=$(docker inspect --format '{{.State.Status}}' "$name")
  if [ "$status" != running ]; then
    echo "::error::the container is $status"
    break
  fi
  if docker exec "$name" note62d-healthcheck 2>/dev/null; then
    echo "healthy after $i s"
    exit 0
  fi
  sleep 1
done
echo "::error::note62d did not become healthy"
docker logs "$name" 2>&1 | tail -50
exit 1
