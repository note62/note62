// Renders every note of Fixtures/SampleVault (Node, no DOM) and reports failures and timing.
// node scripts/render-vault.mjs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { renderMarkdown } from "../src/render.js";
import { buildIndex, envFor } from "./vault-index.mjs";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../Fixtures/SampleVault");
const index = buildIndex(root);
let failed = 0;
let totalMs = 0;
for (const note of index.notes) {
  const text = fs.readFileSync(path.join(root, note), "utf8");
  const t0 = performance.now();
  try {
    const html = renderMarkdown(text, envFor(index, note, text));
    if (/<script|<iframe/i.test(html.replace(/<pre[\s\S]*?<\/pre>/g, "")) && !note.endsWith("Dalsi prvky.md")) throw new Error("unexpected raw script/iframe");
  } catch (e) {
    failed++;
    console.error("FAIL", note, e.message);
  }
  totalMs += performance.now() - t0;
}
console.log(`${index.notes.length} notes rendered, ${failed} failed, ${totalMs.toFixed(0)} ms in total`);
process.exit(failed ? 1 : 0);
