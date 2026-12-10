// @vitest-environment jsdom
import DOMPurify from "dompurify";
import { describe, expect, it } from "vitest";
import { sanitize } from "../src/sanitize.js";
import { render, renderNote } from "./helpers.js";

const clean = (html) => sanitize(DOMPurify, html);

describe("DOMPurify config", () => {
  it("removes scripts, iframes and handlers, keeps safe tags (docs/02)", () => {
    const h = clean(renderNote("format/Dalsi prvky.md"));
    expect(h).not.toContain("<script");
    expect(h).not.toContain("alert(");
    expect(h).not.toContain("<iframe");
    for (const tag of ["<kbd>", "<sub>", "<sup>", "<details>", "<br>"]) expect(h).toContain(tag);
    expect(clean('<img src="x" onerror="alert(1)">')).not.toContain("onerror");
    expect(clean('<a href="javascript:alert(1)">x</a>')).not.toContain("javascript:");
  });
  it("keeps the note62 scheme, data attributes and MathML from KaTeX", () => {
    const h = clean(render("[[A]] $x^2$", { links: { A: "a b.md" } }));
    expect(h).toContain('href="note62://vault/a%20b.md"');
    expect(h).toContain("<math");
    expect(h).toContain("<semantics");
    expect(clean('<p data-line="3">x</p>')).toContain('data-line="3"');
  });
  it("keeps task buttons and diagram placeholders", () => {
    const h = clean(render("- [ ] a\n\n```mermaid\nflowchart LR\nA-->B\n```\n"));
    expect(h).toContain('<button type="button" class="task-circle"');
    expect(h).toContain('class="diagram" data-kind="mermaid"');
    expect(h).toContain("A--&gt;B"); // the source travels as text: DOMPurify drops attributes containing "-->"
  });
  it("sanitises user HTML in diagram sources and attributes", () => {
    const h = clean(render('```mermaid\n"><img src=x onerror=alert(1)>\n```\n'));
    expect(h).not.toContain("<img");
  });
});
