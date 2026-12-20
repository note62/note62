import fs from "node:fs";
import { describe, expect, it } from "vitest";

/** Declarations of the rule whose selector is exactly `selector`, as a map of property to value. */
function declarations(css, selector) {
  const rule = css
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .split("}")
    .find((part) => part.split("{")[0].trim() === selector);
  expect(rule, selector).toBeDefined();
  return Object.fromEntries(
    rule
      .split("{")[1]
      .split(";")
      .map((item) => item.split(":").map((part) => part.trim()))
      .filter(([property]) => property),
  );
}

describe("tables in the preview", () => {
  const css = fs.readFileSync("src/preview.css", "utf8");

  it("a cell never breaks inside a word, so a column is never narrower than its longest word", () => {
    // `overflow-wrap: anywhere` of the body counts every character as a break point for the narrowest column.
    expect(declarations(css, "th, td")["overflow-wrap"]).toBe("break-word");
  });

  it("a header cell is aligned like the cells of its column (start, not the browser default center)", () => {
    // The separator row style is inline and `th.n62-num` is more specific, so both still win over this rule.
    expect(declarations(css, "th")["text-align"]).toBe("start");
    // numbers go to the end of the line: the right left to right, the left right to left (docs/04)
    expect(declarations(css, "th.n62-num, td.n62-num")["text-align"]).toBe("end");
  });

  it("a table wider than the column of text scrolls sideways instead of squeezing its columns", () => {
    const table = declarations(css, "table");
    expect(table.display).toBe("block");
    expect(table["max-width"]).toBe("100%");
    expect(table["overflow-x"]).toBe("auto");
  });
});

describe("tables on paper (export, printing)", () => {
  const css = fs.readFileSync("src/preview.css", "utf8").replace(/\/\*[\s\S]*?\*\//g, "");

  it("a table neither scrolls nor clips its columns when printed", () => {
    const print = css.split("@media print").slice(1).join("\n");
    expect(print).toMatch(/table\s*\{[^}]*display:\s*table[^}]*overflow-x:\s*visible/);
    expect(print).toMatch(/th,\s*td\s*\{[^}]*overflow-wrap:\s*anywhere/);
  });
});
