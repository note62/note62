// Bundle size report (minified, raw and gzip) with and without the heavy parts.
// node scripts/size.mjs  ->  prints a Markdown table (used in docs/adr/0002-nahled.md).
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";
import { buildBundle } from "../build.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, "..");

function walk(dir) {
  const out = [];
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) out.push(...walk(p));
    else out.push(p);
  }
  return out;
}

function measure(outdir) {
  const files = walk(outdir).map((f) => {
    const buf = fs.readFileSync(f);
    return { rel: path.relative(outdir, f), raw: buf.length, gz: zlib.gzipSync(buf, { level: 9 }).length };
  });
  const sum = (list) => list.reduce((a, f) => ({ raw: a.raw + f.raw, gz: a.gz + f.gz }), { raw: 0, gz: 0 });
  const initial = files.filter((f) => f.rel === "preview.js" || f.rel === "preview.css" || f.rel === "index.html" || f.rel.startsWith("assets/"));
  const lazy = files.filter((f) => !initial.includes(f));
  return { files, total: sum(files), initial: sum(initial), lazy: sum(lazy), initialFiles: initial };
}

const kb = (n) => (n / 1024).toFixed(0) + " kB";
const row = (name, m) => `| ${name} | ${kb(m.initial.raw)} (${kb(m.initial.gz)}) | ${kb(m.lazy.raw)} (${kb(m.lazy.gz)}) | ${kb(m.total.raw)} (${kb(m.total.gz)}) |`;

const variants = [
  ["all (mermaid + PlantUML + KaTeX)", []],
  ["without PlantUML", [[/plantuml-loader/, "scripts/stubs/plantuml.js"]]],
  ["without Mermaid", [[/^mermaid$/, "scripts/stubs/mermaid.js"]]],
  ["without Mermaid and PlantUML", [[/^mermaid$/, "scripts/stubs/mermaid.js"], [/plantuml-loader/, "scripts/stubs/plantuml.js"]]],
  ["without Mermaid, PlantUML and KaTeX", [[/^mermaid$/, "scripts/stubs/mermaid.js"], [/plantuml-loader/, "scripts/stubs/plantuml.js"], [/^@vscode\/markdown-it-katex$/, "scripts/stubs/katex-plugin.js"], [/katex\.min\.css$/, "scripts/stubs/empty.css"]]],
];

const results = [];
for (const [name, stubs] of variants) {
  const outdir = path.join(".size-tmp", name.replace(/\W+/g, "-"));
  const { out } = await buildBundle({ outdir, stubs });
  results.push([name, measure(out)]);
}

console.log("| Variant | Loaded at start, raw (gzip) | Loaded on demand, raw (gzip) | Total, raw (gzip) |");
console.log("| --- | --- | --- | --- |");
for (const [name, m] of results) console.log(row(name, m));

const full = results[0][1];
const mermaid = full.files.filter((f) => f.rel.startsWith("chunks/") && !/plantuml|katex/.test(f.rel));
const plantuml = full.files.filter((f) => /plantuml/.test(f.rel));
console.log("\nLazy chunks in the full build: mermaid-related", mermaid.length, "files,", kb(mermaid.reduce((a, f) => a + f.raw, 0)), "raw; plantuml chunk", plantuml.map((f) => `${f.rel} ${kb(f.raw)} (${kb(f.gz)} gzip)`).join(", "));
console.log("Initial files:", full.initialFiles.map((f) => `${f.rel} ${kb(f.raw)} (${kb(f.gz)})`).join(", "));
fs.rmSync(path.join(root, ".size-tmp"), { recursive: true, force: true });
