// node Scripts/summarize-bench.mjs results/bench-macos-release.txt – condensed view of the BENCH: lines.
import fs from "node:fs";

const r = (x) => (typeof x === "number" ? Math.round(x * 10) / 10 : x);
for (const line of fs.readFileSync(process.argv[2], "utf8").split("\n")) {
  if (!line.startsWith("BENCH:")) continue;
  const d = JSON.parse(line.slice(6));
  const [k, v] = Object.entries(d)[0];
  if (k === "allNotes") {
    console.log(k, "notes:", v.count, "diagramErrors:", v.diagramErrors, "consoleErrors:", v.consoleErrors, "max update ms:", Math.max(...v.rows.map((x) => x.total)));
    for (const row of v.rows) if (row.diagramErrors || row.console.length) console.log("   ", row.note, "diagramErrors", row.diagramErrors, row.console);
  } else if (k.startsWith("typing")) {
    const o = {};
    for (const [a, b] of Object.entries(v)) o[a] = typeof b === "object" ? `${r(b.median)} / ${r(b.p95)}` : r(b);
    console.log(k, "(median / p95 ms)", JSON.stringify(o));
  } else {
    console.log(k, JSON.stringify(v, (_k, x) => r(x)).slice(0, 500));
  }
}
