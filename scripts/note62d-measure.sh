#!/bin/bash
# Measures the note62d Docker image on a generated vault (docs/13-headless.md, "Měření paměti a doby indexace"):
#
#   scripts/note62d-measure.sh <image> <vault dir> <result dir> <label>
#
# Starts the image over the vault with an empty index (cold start), waits until GET /healthz answers 200 (note62d
# answers 503 while a vault is being indexed), then lets the server idle for SETTLE seconds (default 60) and restarts
# it over the kept index (warm start). Memory comes from the cgroup of the container (memory.current, memory.peak;
# they include the page cache of the files that were read) and from the process (VmHWM, VmRSS of PID 1). Writes
# <label>.tsv (one row), <label>-memory.csv (memory.current once a second) and <label>-log.txt into the result
# dir. Needs docker (or podman as `docker`) and cgroup v2. Never publishes anything. The token is made up for the run.
set -euo pipefail
image=${1:?usage: $0 <image> <vault dir> <result dir> <label>}
vault=$(cd "${2:?vault dir}" && pwd)
mkdir -p "${3:?result dir}"
out=$(cd "$3" && pwd)
label=${4:?label}
settle=${SETTLE:-60}
limit=${READY_TIMEOUT:-1800}
port=${PORT:-18062}
name=note62d-measure-$$
work=$(mktemp -d)
sampler=""
cleanup() {
  [ -z "$sampler" ] || kill "$sampler" 2>/dev/null || true
  docker rm -f "$name" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

mkdir "$work/index" "$work/state"
# The image runs as uid 1000; the folders must be writable for it whoever owns them.
chmod -R a+rwX "$vault" "$work/index" "$work/state"
token=$(openssl rand -hex 24)

now() { date +%s.%N; }
mib() { awk -v b="$1" 'BEGIN { if (b == "" || b == "n/a") print "n/a"; else printf "%.0f", b / 1048576 }'; }
cg() { docker exec "$name" cat "/sys/fs/cgroup/$1" 2>/dev/null || echo n/a; }
status_kb() { docker exec "$name" awk -v k="$1:" '$1 == k { print $2 }' /proc/1/status 2>/dev/null || echo ""; }
kb_bytes() { awk -v k="$1" 'BEGIN { if (k == "") print "n/a"; else print k * 1024 }'; }

start_container() {
  docker run -d --name "$name" -p "127.0.0.1:$port:8062" \
    -v "$vault:/data/vault" -v "$work/index:/data/index" -v "$work/state:/data/state" \
    -e NOTE62D_ALLOW_INIT=true -e NOTE62D_TOKENS="measure:read:$token" "$image" >/dev/null
}

# Seconds from $1 (a start time) until /healthz answers 200.
wait_ready() {
  local begun=$1 code
  while :; do
    code=$(curl -s -o /dev/null -m 2 -w '%{http_code}' "http://127.0.0.1:$port/healthz" || true)
    [ "$code" = 200 ] && break
    if [ "$(docker inspect --format '{{.State.Status}}' "$name")" != running ]; then
      echo "::error::the container stopped before the index was ready" >&2
      docker logs "$name" 2>&1 | tail -50 >&2
      exit 1
    fi
    if awk -v b="$begun" -v n="$(now)" -v l="$limit" 'BEGIN { exit !(n - b > l) }'; then
      echo "::error::the index was not ready after $limit s" >&2
      docker logs "$name" 2>&1 | tail -50 >&2
      exit 1
    fi
    sleep 0.2
  done
  awk -v b="$begun" -v n="$(now)" 'BEGIN { printf "%.1f", n - b }'
}

echo "time_s,memory_current_bytes" >"$out/$label-memory.csv"
begun=$(now)
start_container
(
  while :; do
    echo "$(awk -v b="$begun" -v n="$(now)" 'BEGIN { printf "%.0f", n - b }'),$(cg memory.current)"
    sleep 1
  done
) >>"$out/$label-memory.csv" 2>/dev/null &
sampler=$!

cold=$(wait_ready "$begun")
echo "cold start: index ready after $cold s"
peak_ready=$(cg memory.peak)
sleep "$settle"
peak=$(cg memory.peak)
current=$(cg memory.current)
anon=$(docker exec "$name" awk '$1 == "anon" { print $2 }' /sys/fs/cgroup/memory.stat 2>/dev/null || echo n/a)
hwm=$(kb_bytes "$(status_kb VmHWM)")
rss=$(kb_bytes "$(status_kb VmRSS)")
stats=$(docker stats --no-stream --format '{{.MemUsage}}' "$name" | sed 's| / .*||')
docker logs "$name" >"$out/$label-log.txt" 2>&1 || true
kill "$sampler" 2>/dev/null || true
sampler=""

begun=$(now)
docker restart "$name" >/dev/null
warm=$(wait_ready "$begun")
echo "warm start: index ready after $warm s"
warm_peak=$(cg memory.peak)
docker logs "$name" >>"$out/$label-log.txt" 2>&1 || true

notes=$(find "$vault" -name '*.md' | wc -l | tr -d ' ')
vault_mib=$(du -sk "$vault" | awk '{ printf "%.0f", $1 / 1024 }')
index_mib=$(du -sk "$work/index" | awk '{ printf "%.0f", $1 / 1024 }')
# One row of the table: notes, vault MiB, index MiB, cold s, warm s, peak cgroup MiB (to ready / over the whole run),
# peak process MiB (VmHWM), steady cgroup MiB, steady anonymous MiB, steady process MiB (VmRSS), docker stats, warm peak.
printf '| %s | %s | %s | %s | %s | %s / %s | %s | %s | %s | %s | %s | %s |\n' \
  "$notes" "$vault_mib" "$index_mib" "$cold" "$warm" "$(mib "$peak_ready")" "$(mib "$peak")" "$(mib "$hwm")" \
  "$(mib "$current")" "$(mib "$anon")" "$(mib "$rss")" "$stats" "$(mib "$warm_peak")" | tee "$out/$label.tsv"
