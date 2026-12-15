// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import DOMPurify from "dompurify";
import { sanitize } from "../src/sanitize.js";
import { columnWidths } from "../src/plugins/tablewidths.js";
import { render } from "./helpers.js";

const widths = (html) => [...html.matchAll(/<col style="width:([\d.]+)%">/g)].map((m) => Number(m[1]));

describe("table column widths from the separator row (docs/02)", () => {
  it("takes the ratio from the number of dashes", () => {
    const html = render("| a | b |\n|---|------|\n| 1 | 2 |\n");
    expect(widths(html)).toEqual([33.3, 66.7]);
    expect(html).toContain('<table class="n62-col-widths"');
  });

  it("keeps the automatic layout for equally long cells", () => {
    for (const src of ["| a | b |\n|---|---|\n| 1 | 2 |\n", "| a | b |\n| -- | -- |\n| 1 | 2 |\n"]) {
      const html = render(src);
      expect(html).not.toContain("colgroup");
      expect(html).not.toContain("n62-col-widths");
    }
  });

  it("counts alignment colons and keeps the alignment", () => {
    const html = render("| a | b | c |\n|:--|:----:|--:|\n| 1 | 2 | 3 |\n");
    expect(widths(html)).toEqual([25, 50, 25]);
    expect(html).toContain('style="text-align:left"');
    expect(html).toContain('style="text-align:center"');
    expect(html).toContain('style="text-align:right"');
  });

  it("works without outer pipes and with a trailing + of multimd", () => {
    expect(columnWidths("-- | ------")).toEqual([25, 75]);
    expect(columnWidths("|---|------+|")).toEqual([33.3, 66.7]);
  });

  it("works with a colspan row", () => {
    const html = render("| Fáze | Obsah ||\n| ---- | ---- | ---------- |\n| 1 | MVP | Mac |\n| ^^ | Sync | CloudKit |\n");
    expect(widths(html)).toEqual([22.2, 22.2, 55.6]);
    expect(html).toContain('colspan="2"');
    expect(html).toContain('rowspan="2"');
  });

  it("puts the colgroup after the caption and inside a blockquote", () => {
    const html = render("[Cap]\n| a | b |\n|-|---|\n| 1 | 2 |\n");
    expect(html.indexOf("</caption>")).toBeLessThan(html.indexOf("<colgroup>"));
    expect(html.indexOf("<colgroup>")).toBeLessThan(html.indexOf("<thead"));
    expect(widths(render("> | a | b |\n> |-|---|\n> | 1 | 2 |\n"))).toEqual([25, 75]);
  });

  it("survives the sanitizer", () => {
    const out = sanitize(DOMPurify, render("| a | b |\n|---|------|\n| 1 | 2 |\n"));
    expect(widths(out)).toEqual([33.3, 66.7]);
    expect(out).toContain("n62-col-widths");
  });
});
