// @vitest-environment jsdom
import DOMPurify from "dompurify";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { renderMarkdown } from "../src/render.js";
import { sanitize } from "../src/sanitize.js";

// A destination in the scheme of the preview (`note62://vault/...`) is kept by the renderer, passes the sanitizer and
// is served from the vault (`PreviewSchemeHandler`): protection must see it as a link to that file. The table is read
// here (what the renderer emits, which file the URL names) and by MarkdownKitTests and SharedUITests (docs/16).
const DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../Fixtures/Conformance");
const cases = JSON.parse(fs.readFileSync(path.join(DIR, "vault-urls.json"), "utf8"));

/** The first URL of the page: an image, a link or the `url(...)` of a style, as the sanitized page has it. */
function emitted(markdown) {
  const out = renderMarkdown(markdown, { notePath: "Note.md" });
  const html = sanitize(DOMPurify, typeof out === "string" ? out : out.html);
  const found = /(?:src|href)="([^"]*)"|url\(([^)]*)\)/.exec(html);
  if (!found) return null;
  const text = found[1] ?? found[2];
  return text.replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&#39;/g, "'").replace(/&amp;/g, "&");
}

/** The file of the vault a URL names, as a browser reads the URL (dot segments resolved, they stop at the root). */
function served(url) {
  let u;
  try {
    u = new URL(url);
  } catch {
    return null;
  }
  if (u.protocol !== "note62:" || u.hostname.toLowerCase() !== "vault") return null;
  let decoded;
  try {
    decoded = decodeURIComponent(u.pathname);
  } catch {
    return null;
  }
  if (decoded.includes("\\") || decoded.includes("\0")) return null;
  const parts = [];
  for (const seg of decoded.split("/")) {
    if (seg === "" || seg === ".") continue;
    if (seg === "..") parts.pop();
    else parts.push(seg);
  }
  return parts.length ? parts.join("/") : null;
}

describe("vault URLs", () => {
  it("has cases", () => {
    expect(cases.length).toBeGreaterThan(25);
  });

  // A key that is absent means `null` (the table is written by SharedUITests, which leaves out what is nil).
  for (const { markdown, url = null, served: expected = null } of cases) {
    it(`renders ${JSON.stringify(markdown)} as ${JSON.stringify(url)}, the file ${JSON.stringify(expected)}`, () => {
      const found = emitted(markdown);
      expect(found).toBe(url);
      expect(found === null ? null : served(found)).toBe(expected);
    });
  }
});

// The text that protection writes for a link redirected to the encrypted copy of a shared attachment
// (`AttachmentLinkRedirectTests`): the renderer must show the copy.
describe("redirected vault URLs", () => {
  for (const { markdown, rewritten, copy } of cases.filter((c) => c.rewritten)) {
    it(`renders ${JSON.stringify(rewritten)} as the copy ${JSON.stringify(copy)}`, () => {
      const found = emitted(rewritten);
      expect(found === null ? null : served(found)).toBe(copy);
      expect(markdown).not.toBe(rewritten);
    });
  }
});
