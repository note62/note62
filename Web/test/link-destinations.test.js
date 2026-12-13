import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { renderMarkdown } from "../src/render.js";

// The destination of a Markdown link is read by the renderer (backslash escapes, character references, `<...>`,
// titles, link definitions) and by MarkdownKit, which protection uses to find the files a note shows. Both read this
// table: the renderer must give `path`, and MarkdownKitTests and SharedUITests expect the same (docs/16).
const FIXTURE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../Fixtures/Conformance/link-destinations.json");
const cases = JSON.parse(fs.readFileSync(FIXTURE, "utf8"));

function unescapeHTML(text) {
  return text.replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&#39;/g, "'").replace(/&amp;/g, "&");
}

describe("link destinations", () => {
  it("has cases", () => {
    expect(cases.length).toBeGreaterThan(30);
  });

  for (const { markdown, path: expected } of cases) {
    it(`renders ${JSON.stringify(markdown)} as ${JSON.stringify(expected)}`, () => {
      const out = renderMarkdown(markdown, { notePath: "Note.md" });
      const html = typeof out === "string" ? out : out.html;
      const found = /data-path="([^"]*)"/.exec(html);
      expect(found && unescapeHTML(found[1])).toBe(expected);
    });
  }
});
