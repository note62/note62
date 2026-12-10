import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { renderMarkdown } from "../src/render.js";
import { buildIndex, envFor } from "../scripts/vault-index.mjs";

export const VAULT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../Fixtures/SampleVault");
export const index = buildIndex(VAULT);

export function readNote(rel) {
  return fs.readFileSync(path.join(VAULT, rel), "utf8");
}

/** Renders a note of the sample vault with links resolved like the Swift side does. */
export function renderNote(rel) {
  const text = readNote(rel);
  return renderMarkdown(text, envFor(index, rel, text));
}

/** Renders a snippet as if it were in `notePath` (links given explicitly). */
export function render(text, env = {}) {
  return renderMarkdown(text, { notePath: "Note.md", ...env });
}
