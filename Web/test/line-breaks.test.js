import { describe, expect, it } from "vitest";
import { render } from "./helpers.js";
import { renderMarkdown } from "../src/render.js";

describe("single line breaks (docs/02)", () => {
  it("renders a soft break as <br> by default", () => {
    expect(render("a\nb\n")).toMatch(/<p[^>]*>a<br>\s*b<\/p>/);
  });
  it("keeps CommonMark soft breaks with strictLineBreaks", () => {
    const html = render("a\nb\n", { strictLineBreaks: true });
    expect(html).not.toContain("<br");
    expect(html).toMatch(/<p[^>]*>a\s+b<\/p>/);
  });
  it("leaves hard breaks and blank-line paragraphs alone in both modes", () => {
    for (const strictLineBreaks of [false, true]) {
      expect(render("a  \nb\n", { strictLineBreaks })).toMatch(/a<br>\s*b/);
      expect(render("a\n\nb\n", { strictLineBreaks }).match(/<p/g)).toHaveLength(2);
    }
  });
  it("applies inside list items, quotes and table-free inline code stays intact", () => {
    expect(render("- a\n  b\n")).toMatch(/<li[^>]*>a<br>\s*b<\/li>/);
    expect(render("> a\n> b\n")).toMatch(/a<br>\s*b/);
    expect(render("`a b`\n")).not.toContain("<br");
  });
  it("is inherited by embedded notes", () => {
    const env = { notes: { "N.md": "x\ny\n" }, links: { N: "N.md" } };
    expect(renderMarkdown("![[N]]\n", { notePath: "A.md", ...env })).toMatch(/x<br>\s*y/);
    expect(renderMarkdown("![[N]]\n", { notePath: "A.md", ...env, strictLineBreaks: true })).not.toContain("<br");
  });
});
