import fs from "node:fs";
import { describe, expect, it } from "vitest";

// The radii of the preview follow `corners` of the theme (docs/14): `--n62-corners` is the factor, 1 without a value.
const css = fs.readFileSync(new URL("../src/preview.css", import.meta.url), "utf8");
const SCALED = "var(--n62-corners, 1)";

/** The radius of a rule in pixels, for a factor of the theme. */
function radius(selector, factor) {
  const start = css.indexOf(`\n${selector} {`);
  expect(start, selector).toBeGreaterThan(-1);
  const rule = css.slice(start, css.indexOf("}", start));
  const value = rule.match(/border-radius: ([^;]+);/)[1];
  const [, size] = value.match(/calc\((\d+)px \* var\(--n62-corners, 1\)\)/) ?? [];
  expect(size, `${selector}: ${value}`).toBeDefined();
  return Number(size) * factor;
}

describe("the corners of the theme", () => {
  // As the style sheet had them before the scale.
  const before = {
    "img.embed": 4, code: 4, pre: 8, mark: 3, kbd: 4, ".tag": 10, ".chip": 6, ".tasks-block": 8, ".view-block": 8,
    ".view-open": 6, ".view-lane": 8, ".view-card": 6, ".embed-pdf .pdf-frame": 8, ".embed-file": 6,
    ".table-of-contents": 8, ".diagram-error": 8, ".diagram.zoomable": 6, ".diagram-zoom-panel": 10,
  };

  it("keep every radius without a value in the theme", () => {
    for (const [selector, size] of Object.entries(before)) expect(radius(selector, 1), selector).toBe(size);
    expect(css).toContain(`border-radius: calc((8px - 2px * var(--stripe)) * ${SCALED})`);
  });

  it("follow the factor of the theme", () => {
    expect(radius("pre", 0)).toBe(0);
    expect(radius("pre", 0.5)).toBe(4);
    expect(radius(".diagram-zoom-panel", 1.6)).toBe(16);
  });

  it("leave capsules, circles and check boxes alone", () => {
    const fixed = [...css.matchAll(/border-radius: ([^;]+);/g)].map((m) => m[1]).filter((v) => !v.includes(SCALED));
    expect(fixed).toEqual(["999px", "0.25em", "50%"]);
  });
});
