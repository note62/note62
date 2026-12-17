// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import DOMPurify from "dompurify";
import { sanitize } from "../src/sanitize.js";
import { columnWidths, lineWidth } from "../src/plugins/tablewidths.js";
import { render } from "./helpers.js";

const widths = (html) => [...html.matchAll(/<col style="width:([\d.]+)%">/g)].map((m) => Number(m[1]));
const table = "| a | b |\n|---|------|\n| 1 | 2 |\n";
const withWidths = (lines, body = table) => `<!-- table\n${lines.join("\n")}\n-->\n${body}`;

describe("table column widths from width(n) (docs/22)", () => {
  it("takes the ratio from width(n)", () => {
    const html = render(withWidths(["width(1)", "width(2)"]));
    expect(widths(html)).toEqual([33.3, 66.7]);
    expect(html).toContain('<table class="n62-col-widths"');
  });

  it("ignores the dashes of the separator row", () => {
    for (const src of [table, "| a | b |\n|---|---|\n| 1 | 2 |\n", "| a | b |\n|:--|-------:|\n| 1 | 2 |\n"]) {
      const html = render(src);
      expect(html).not.toContain("colgroup");
      expect(html).not.toContain("n62-col-widths");
    }
  });

  it("gives columns without width the share 1", () => {
    expect(widths(render(withWidths(["width(3)", "-"])))).toEqual([75, 25]);
    expect(widths(render(withWidths(["-", "width(3)"])))).toEqual([25, 75]);
  });

  it("keeps the automatic layout without any width", () => {
    const html = render(withWidths(["date", "number(0), sum"]));
    expect(html).not.toContain("colgroup");
    expect(html).toContain("<table");
  });

  it("combines width with other items in any order", () => {
    expect(widths(render(withWidths(["money(CZK, 0), sum, width(2)", "WIDTH(1), date"])))).toEqual([66.7, 33.3]);
  });

  it("skips an invalid width and takes the first valid one", () => {
    expect(widths(render(withWidths(["width(0)", "width(x), width(2)"])))).toEqual([33.3, 66.7]);
    expect(render(withWidths(["width(0)", "width(-1), width()"]))).not.toContain("colgroup");
    expect(lineWidth("width(0), width(1.5), width(2)")).toBe(1.5);
  });

  it("ignores extra directive lines and takes the column count from the separator row", () => {
    expect(widths(render(withWidths(["width(1)", "width(1)", "width(8)"])))).toEqual([50, 50]);
    expect(columnWidths(["width(2)"], 3)).toEqual([50, 25, 25]);
  });

  it("needs the comment right above the table", () => {
    expect(render(`<!-- table\nwidth(1)\nwidth(2)\n-->\n\n${table}`)).not.toContain("colgroup");
    expect(render(`<!-- note\nwidth(1)\nwidth(2)\n-->\n${table}`)).not.toContain("colgroup");
    expect(render(`<!-- table\nwidth(1)\nwidth(2)\n-->\ntext\n\n${table}`)).not.toContain("colgroup");
  });

  it("ignores a look-alike comment in a code block", () => {
    expect(render(`    <!-- table\n    width(1)\n    width(3)\n    -->\n${table}`)).not.toContain("colgroup");
    expect(render("```\n<!-- table\nwidth(1)\nwidth(3)\n-->\n```\n" + table)).not.toContain("colgroup");
  });

  it("works with a colspan row", () => {
    const body = "| Fáze | Obsah ||\n| ---- | ---- | ---------- |\n| 1 | MVP | Mac |\n| ^^ | Sync | CloudKit |\n";
    const html = render(withWidths(["width(2)", "width(2)", "width(5)"], body));
    expect(widths(html)).toEqual([22.2, 22.2, 55.6]);
    expect(html).toContain('colspan="2"');
    expect(html).toContain('rowspan="2"');
  });

  it("keeps the alignment from the separator row", () => {
    const body = "| a | b | c |\n|:--|:----:|--:|\n| 1 | 2 | 3 |\n";
    const html = render(withWidths(["width(1)", "width(2)", "width(1)"], body));
    expect(widths(html)).toEqual([25, 50, 25]);
    expect(html).toContain('style="text-align:left"');
    expect(html).toContain('style="text-align:center"');
    expect(html).toContain('style="text-align:right"');
  });

  it("puts the colgroup after the caption and inside a blockquote", () => {
    const html = render(withWidths(["width(1)", "width(3)"], "[Cap]\n| a | b |\n|-|---|\n| 1 | 2 |\n"));
    expect(html.indexOf("</caption>")).toBeLessThan(html.indexOf("<colgroup>"));
    expect(html.indexOf("<colgroup>")).toBeLessThan(html.indexOf("<thead"));
    const quoted = "> <!-- table\n> width(1)\n> width(3)\n> -->\n> | a | b |\n> |-|-|\n> | 1 | 2 |\n";
    expect(widths(render(quoted))).toEqual([25, 75]);
  });

  it("survives the sanitizer", () => {
    const out = sanitize(DOMPurify, render(withWidths(["width(1)", "width(2)"])));
    expect(widths(out)).toEqual([33.3, 66.7]);
    expect(out).toContain("n62-col-widths");
  });
});
