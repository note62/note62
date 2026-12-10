// Debug helper: node scripts/render-one.mjs "format/Callouty.md" – prints the HTML of one sample note.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { renderMarkdown } from "../src/render.js";
import { buildIndex, envFor } from "./vault-index.mjs";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../Fixtures/SampleVault");
const rel = process.argv[2];
const text = fs.readFileSync(path.join(root, rel), "utf8");
const index = buildIndex(root);
console.log(renderMarkdown(text, envFor(index, rel, text)));
