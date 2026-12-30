// Builds the script the Share extension runs in Safari, or checks that the committed one is current.
//
//   node scripts/clipper.mjs           write it
//   node scripts/clipper.mjs --check   fail (exit 1) when it differs from what the sources give

import { build } from "esbuild";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const web = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const OUT = path.resolve(web, "../Apps/Note62-iOS-ShareExtension/ArticlePreprocessing.js");

const banner = `// Made by Web/scripts/clipper.mjs from Web/clipper, do not edit. Contains Readability (Apache-2.0,
// Copyright (c) 2010 Arc90 Inc) and Turndown (MIT, Copyright (c) 2017 Dom Christie), see THIRD_PARTY_NOTICES.md.`;

export async function script() {
  const result = await build({
    absWorkingDir: web,
    entryPoints: ["clipper/preprocess.js"],
    bundle: true,
    format: "iife",
    platform: "browser",
    target: ["safari17"],
    minify: true,
    legalComments: "none",
    banner: { js: banner },
    write: false,
  });
  return result.outputFiles[0].text;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const text = await script();
  if (!process.argv.includes("--check")) {
    fs.writeFileSync(OUT, text);
    console.log(`script written: ${Buffer.byteLength(text)} bytes`);
  } else if (!fs.existsSync(OUT) || fs.readFileSync(OUT, "utf8") !== text) {
    console.error("ArticlePreprocessing.js is not current. Run `npm run bundle` in Web/ and commit the result.");
    process.exit(1);
  } else {
    console.log("script is current");
  }
}
