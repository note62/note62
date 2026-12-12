import fs from "node:fs";
import { describe, expect, it } from "vitest";
import { compute, outputFile, serialize, signature } from "../scripts/conformance-signatures.mjs";

// Issue #172: the signatures of the preview that MarkdownKitTests compares with are in the repository; this
// keeps them true to the renderer (a change of the preview or of markdown-it shows up here first).
describe("conformance signatures", () => {
  it("counts the elements of an HTML output", () => {
    const html = '<h2 id="a">A</h2><ul><li><input type="checkbox"> <em>x</em> <code>c</code></li></ul><pre><code>b</code></pre><hr>';
    expect(signature(html)).toEqual({ h2: 1, codeBlock: 1, codeSpan: 1, hr: 1, item: 1, task: 1, em: 1 });
  });

  it("Fixtures/Conformance/markdown-it-signatures.json is current", () => {
    expect(fs.readFileSync(outputFile, "utf8") === serialize(compute())).toBe(true);
  });
});
