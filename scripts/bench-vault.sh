#!/bin/bash
# Measures Note62 on big generated vaults (docs/21-overeni-pred-zkusebnim-provozem.md): start until the tree is shown, the
# first indexing, search, switching notes, memory. Release builds, every measurement in a process of its own, repeated
# RUNS times; the table has the median of the runs.
#
#   scripts/bench-vault.sh                         5 000 and 20 000 notes, 3 runs
#   scripts/bench-vault.sh --sizes "10000" --runs 5
#   scripts/bench-vault.sh --with-editor           also the editor's own benchmark (tokenizing a 1 MB note)
#
# Options: --sizes "N N", --runs N, --seed N (default 1), --work DIR (default $TMPDIR/note62-bench; the generated
# vaults live there and are never inside the repository), --with-editor.
# Nothing is written to the repository; a run needs a few GB of free disk space per 20 000 notes. The table is put
# together by python3 (part of the command line tools of macOS).
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
SIZES="5000 20000"
RUNS=3
SEED=1
WORK=${TMPDIR:-/tmp}/note62-bench
EDITOR_BENCH=0
while [ $# -gt 0 ]; do
  case "$1" in
    --sizes) SIZES=$2; shift 2 ;;
    --runs) RUNS=$2; shift 2 ;;
    --seed) SEED=$2; shift 2 ;;
    --work) WORK=$2; shift 2 ;;
    --with-editor) EDITOR_BENCH=1; shift ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done

case "$WORK" in
  /?*) ;;
  *) echo "--work must be an absolute path, got '$WORK'" >&2; exit 2 ;;
esac
[ "$WORK" != "/" ] || { echo "--work must not be /" >&2; exit 2; }
SCRATCH="$ROOT/.build/bench"
echo "== build (release)"
swift build -c release --package-path "$ROOT/Tools/gen-vault" --scratch-path "$SCRATCH" >/dev/null
swift build -c release --package-path "$ROOT/Packages/IndexKit" --product index-bench --scratch-path "$SCRATCH" >/dev/null
swift build -c release --package-path "$ROOT/Packages/SharedUI" --product shared-ui-bench --scratch-path "$SCRATCH" >/dev/null
BIN="$SCRATCH/out/Products/Release"
[ -x "$BIN/gen-vault" ] || BIN=$(dirname "$(find "$SCRATCH" -name gen-vault -type f -perm -u+x | head -1)")

mkdir -p "$WORK/out"
rm -f "$WORK"/out/*.tsv "$WORK"/out/*.txt "$WORK"/out/*.log  # results of an earlier invocation must not mix into this one
echo "== machine"
CHIP=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || uname -m)
MEMORY_GB=$(($(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824))
echo "$CHIP, $MEMORY_GB GB RAM, $(sw_vers -productName 2>/dev/null || uname -s) $(sw_vers -productVersion 2>/dev/null || uname -r), $(swift --version 2>&1 | head -1)"

for N in $SIZES; do
  # The vault of one size and seed; it is built beside it and moved here only when it is complete.
  BASE="$WORK/base-$N-seed$SEED"
  if [ ! -f "$BASE/.complete" ]; then
    echo "== generate $N notes (seed $SEED)"
    rm -rf "$BASE" "$BASE.part"
    "$BIN/gen-vault" --count "$N" --seed "$SEED" "$BASE.part" >"$WORK/gen-$N.log"
    tail -3 "$WORK/gen-$N.log"
    "$BIN/index-bench" "$BASE.part" --prepare
    touch "$BASE.part/.complete"
    mv "$BASE.part" "$BASE"
  fi
  RUN=1
  while [ "$RUN" -le "$RUNS" ]; do
    echo "== $N notes, run $RUN of $RUNS"
    VAULT="$WORK/run-$N"
    rm -rf "$VAULT" "$WORK/index-$N"
    cp -cR "$BASE" "$VAULT" 2>/dev/null || cp -R "$BASE" "$VAULT"
    "$BIN/index-bench" "$VAULT" --tsv "$WORK/out/index-$N-$RUN.tsv" >/dev/null
    rm -rf "$VAULT"
    cp -cR "$BASE" "$VAULT" 2>/dev/null || cp -R "$BASE" "$VAULT"
    # The first run of the window has no index (it builds one); the second one starts with the finished index.
    "$BIN/shared-ui-bench" "$VAULT" --index-dir "$WORK/index-$N" --tsv "$WORK/out/ui-cold-$N-$RUN.tsv" >/dev/null
    "$BIN/shared-ui-bench" "$VAULT" --index-dir "$WORK/index-$N" --tsv "$WORK/out/ui-warm-$N-$RUN.tsv" >/dev/null
    rm -rf "$VAULT" "$WORK/index-$N"
    RUN=$((RUN + 1))
  done
done

if [ "$EDITOR_BENCH" = 1 ]; then
  echo "== editor benchmark (1 MB note), $RUNS runs"
  RUN=1
  while [ "$RUN" -le "$RUNS" ]; do
    swift test -c release -Xswiftc -enable-testing --package-path "$ROOT/Packages/EditorKit" --scratch-path "$SCRATCH" \
      --filter LatencyTests 2>&1 | tee "$WORK/out/editor-$RUN.log" | grep -E "EditorKit (latency|plan)" >"$WORK/out/editor-$RUN.txt"
    RUN=$((RUN + 1))
  done
fi

python3 - "$WORK/out" "$RUNS" "$CHIP, $MEMORY_GB GB RAM" "$EDITOR_BENCH" $SIZES <<'PY'
import glob, os, re, statistics, sys

out, runs, machine, with_editor = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4] == "1"
sizes = sys.argv[5:]


def load(pattern):
    """metric name -> values of the runs (in the order of the files)."""
    table = {}
    unit = {}
    for path in sorted(glob.glob(os.path.join(out, pattern))):
        for line in open(path, encoding="utf-8"):
            name, value, kind = line.rstrip("\n").split("\t")
            table.setdefault(name, []).append(float(value))
            unit[name] = kind
    return table, unit


def fmt(value):
    return f"{value:,.0f}" if value >= 100 else f"{value:,.1f}" if value >= 10 else f"{value:,.2f}"


print()
print(f"Machine: {machine}; {runs} runs, median (min-max)")
for size in sizes:
    print()
    print(f"### {int(size):,} notes".replace(",", " "))
    print()
    print("| Měření | Medián | Min–max | Jednotka |")
    print("| --- | ---: | ---: | --- |")
    for label, pattern in (("index-bench", f"index-{size}-*.tsv"), ("okno, první spuštění (index se staví)", f"ui-cold-{size}-*.tsv"),
                           ("okno, další spuštění (index už je)", f"ui-warm-{size}-*.tsv")):
        table, unit = load(pattern)
        for name, values in table.items():
            print(f"| {label}: {name} | {fmt(statistics.median(values))} | {fmt(min(values))}–{fmt(max(values))} | {unit[name]} |")

if with_editor:
    print()
    print("### Editor (poznámka 1 MB)")
    print()
    for path in sorted(glob.glob(os.path.join(out, "editor-*.txt"))):
        print(open(path, encoding="utf-8").read().strip())
PY
