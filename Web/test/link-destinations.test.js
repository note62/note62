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

  for (const { markdown, path: expected, paths } of cases) {
    it(`renders ${JSON.stringify(markdown)} as ${JSON.stringify(expected)}`, () => {
      const out = renderMarkdown(markdown, { notePath: "Note.md" });
      const html = typeof out === "string" ? out : out.html;
      const found = /data-path="([^"]*)"/.exec(html);
      expect(found && unescapeHTML(found[1])).toBe(expected);
      // A text that shows several files (an image inside a link) lists them all, in the order of the renderer.
      if (paths) {
        const all = [...html.matchAll(/data-path="([^"]*)"/g)].map((m) => unescapeHTML(m[1]));
        expect(all).toEqual(paths);
      }
    });
  }
});

// A link that was redirected to the encrypted copy of a shared attachment (docs/16): the texts below are what
// `AttachmentLinkRedirectTests` (SharedUI) writes for the table above; the renderer must show the copy.
const REDIRECTS = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../Fixtures/Conformance/link-redirects.json");
const redirects = JSON.parse(fs.readFileSync(REDIRECTS, "utf8"));

describe("redirected link destinations", () => {
  it("has every case of the table", () => {
    expect(redirects.length).toBe(cases.filter((c) => c.path && !c.paths).length);
  });

  for (const { rewritten, path: expected } of redirects) {
    it(`renders ${JSON.stringify(rewritten)} as ${JSON.stringify(expected)}`, () => {
      const out = renderMarkdown(rewritten, { notePath: "Note.md" });
      const html = typeof out === "string" ? out : out.html;
      const found = /data-path="([^"]*)"/.exec(html);
      expect(found && unescapeHTML(found[1])).toBe(expected);
    });
  }
});
