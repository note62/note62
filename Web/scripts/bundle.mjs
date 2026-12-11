// Builds the JS bundle that PreviewKit ships as a package resource, or checks that the committed bundle
// is current.
//
//   node scripts/bundle.mjs           build into Packages/PreviewKit/Sources/PreviewKit/Resources/web
//                                     and write web/bundle-manifest.json
//   node scripts/bundle.mjs --check   fail (exit 1) when the bundle does not match the sources
//
// The manifest holds a hash of everything the bundle is built from (src/, build.mjs, package.json,
// package-lock.json, the build stubs) and the SHA-256 of every output file. `--check` compares the
// input hash, so it needs no build and no node_modules; it also verifies every output file, so a bundle
// that was edited by hand or only partly committed is caught too. The Swift tests run the file part.

import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const web = path.resolve(here, "..");
export const OUT = path.resolve(web, "../Packages/PreviewKit/Sources/PreviewKit/Resources/web");
const MANIFEST = "bundle-manifest.json";

const sha = (data) => createHash("sha256").update(data).digest("hex");

function walk(dir, base = dir) {
  const files = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) files.push(...walk(full, base));
    else if (entry.isFile()) files.push(path.relative(base, full).split(path.sep).join("/"));
  }
  return files.sort();
}

/** Hash of everything the bundle is built from. */
export function inputHash() {
  const inputs = [
    ...walk(path.join(web, "src")).map((f) => `src/${f}`),
    ...walk(path.join(web, "scripts/stubs")).map((f) => `scripts/stubs/${f}`),
    "build.mjs",
    "package.json",
    "package-lock.json",
  ];
  const h = createHash("sha256");
  for (const f of inputs) h.update(`${f}\0${sha(fs.readFileSync(path.join(web, f)))}\n`);
  return h.digest("hex");
}

function outputFiles(dir) {
  return walk(dir).filter((f) => f !== MANIFEST);
}

export function check() {
  const problems = [];
  const manifestPath = path.join(OUT, MANIFEST);
  if (!fs.existsSync(manifestPath)) return [`${MANIFEST} is missing`];
  const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
  if (manifest.inputHash !== inputHash()) problems.push("the sources changed since the bundle was built");
  const listed = Object.keys(manifest.files).sort();
  const present = outputFiles(OUT);
  for (const f of listed) {
    if (!present.includes(f)) problems.push(`missing file ${f}`);
    else if (sha(fs.readFileSync(path.join(OUT, f))) !== manifest.files[f]) problems.push(`file differs from the manifest: ${f}`);
  }
  for (const f of present) if (!listed.includes(f)) problems.push(`file not in the manifest: ${f}`);
  return problems;
}

async function build() {
  const { buildBundle } = await import("../build.mjs");
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "note62-bundle-"));
  try {
    const { out } = await buildBundle({ outdir: path.join(tmp, "dist") });
    fs.rmSync(OUT, { recursive: true, force: true });
    fs.mkdirSync(path.dirname(OUT), { recursive: true });
    fs.cpSync(out, OUT, { recursive: true });
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
  const files = {};
  for (const f of outputFiles(OUT)) files[f] = sha(fs.readFileSync(path.join(OUT, f)));
  fs.writeFileSync(path.join(OUT, MANIFEST), JSON.stringify({ inputHash: inputHash(), files }, null, 1) + "\n");
  console.log(`bundle written: ${Object.keys(files).length} files`);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  if (process.argv.includes("--check")) {
    const problems = check();
    if (problems.length) {
      console.error("The PreviewKit bundle is not current:\n  " + problems.join("\n  ") + "\nRun `npm run bundle` in Web/ and commit the result.");
      process.exit(1);
    }
    console.log("bundle is current");
  } else {
    await build();
  }
}
