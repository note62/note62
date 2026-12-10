// Builds dist/: index.html, preview.js (core), lazy chunks (mermaid, PlantUML, ...), preview.css, fonts.
// Usage: node build.mjs [--dev] [--no-mermaid] [--no-plantuml] [--outdir dist]
import { build } from "esbuild";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));

/** Stubs replace heavy libraries for the size measurements (scripts/size.mjs). */
export function stubPlugin(stubs) {
  return {
    name: "stubs",
    setup(b) {
      b.onResolve({ filter: /.*/ }, (args) => {
        for (const [re, file] of stubs) {
          if (re.test(args.path)) return { path: path.join(here, file) };
        }
      });
    },
  };
}

export async function buildBundle({ outdir = "dist", dev = false, stubs = [], metafile = false } = {}) {
  const out = path.resolve(here, outdir);
  fs.rmSync(out, { recursive: true, force: true });
  fs.mkdirSync(out, { recursive: true });
  const result = await build({
    absWorkingDir: here,
    entryPoints: { preview: "src/app.js" },
    outdir: out,
    bundle: true,
    format: "esm",
    splitting: true,
    chunkNames: "chunks/[name]-[hash]",
    assetNames: "assets/[name]-[hash]",
    target: ["safari17"],
    minify: !dev,
    sourcemap: dev ? "inline" : false,
    legalComments: "none",
    metafile,
    logLevel: "warning",
    // KaTeX ships woff2 + woff + ttf; WebKit takes woff2, the rest would only add size
    loader: { ".woff2": "file", ".woff": "empty", ".ttf": "empty" },
    plugins: [stubPlugin([[/^url$/, "scripts/stubs/empty.js"], ...stubs])],
    define: { "process.env.NODE_ENV": '"production"' },
  });
  fs.copyFileSync(path.join(here, "src/index.html"), path.join(out, "index.html"));
  return { out, metafile: result.metafile };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const args = process.argv.slice(2);
  const stubs = [];
  if (args.includes("--no-mermaid")) stubs.push([/^mermaid$/, "scripts/stubs/mermaid.js"]);
  if (args.includes("--no-plantuml")) stubs.push([/plantuml-loader/, "scripts/stubs/plantuml.js"]);
  const outdir = args.includes("--outdir") ? args[args.indexOf("--outdir") + 1] : "dist";
  const { out } = await buildBundle({ outdir, dev: args.includes("--dev"), stubs });
  console.log("built", out);
}
