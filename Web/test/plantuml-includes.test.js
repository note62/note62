// @vitest-environment jsdom
// Which `!include` lines the bundled PlantUML engine really asks for, case by case
// (Fixtures/Conformance/plantuml-includes.json). The Swift `PlantUMLLineScanner` is checked against the same table
// (`PlantUMLScannerConformanceTests`), so the host answers the lines the engine will ask for, and only those.
// The engine runs for real here (TeaVM build, no network, no file system): the loaders only record what is asked.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { beforeAll, describe, expect, it } from "vitest";

const table = JSON.parse(
  fs.readFileSync(path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../Fixtures/Conformance/plantuml-includes.json"), "utf8"),
);

const DIRECTIVE = /!include(?:url|_once|_many|sub)?[ \t]+(\S.*)$/;
let requests = [];
let renderToString;

beforeAll(async () => {
  // jsdom has no canvas and no layout: the engine only needs text metrics, which a fixed width stands in for
  const context = new Proxy(
    {},
    {
      get: (_t, key) =>
        key === "measureText"
          ? (text) => ({ width: String(text).length * 7, actualBoundingBoxAscent: 10, actualBoundingBoxDescent: 3 })
          : () => {},
      set: () => true,
    },
  );
  window.HTMLCanvasElement.prototype.getContext = () => context;
  window.Element.prototype.getBBox = function () {
    return { x: 0, y: 0, width: (this.textContent || "").length * 7, height: 14 };
  };
  window.Element.prototype.getComputedTextLength = function () {
    return (this.textContent || "").length * 7;
  };
  globalThis.PLANTUML_FILE_LOADER = (file, _from, ok) => {
    requests.push(file);
    ok(file, "' stub");
  };
  globalThis.PLANTUML_STDLIB_LOADER = (name, ok) => {
    requests.push(`<${name}>`);
    ok(name, "' stub");
  };
  ({ renderToString } = await import("@plantuml/core"));
});

/** The lines of `source` whose include the engine asked for (a line is its trimmed text, as the host keys it). */
function askedLines(source, asked) {
  const set = new Set(asked);
  const lines = [];
  for (const raw of source.split("\n")) {
    const line = raw.trim();
    const match = DIRECTIVE.exec(line);
    if (!match || lines.includes(line)) continue;
    const argument = match[1].replace(/\/'.*?'\//g, "").trim();
    const request = argument.startsWith("<")
      ? argument.startsWith("<C4/") ? "<c4.min.js>" : null
      : line.includes("!includesub") ? argument.replace(/!.*$/, "") : argument;
    if (request !== null && set.has(request)) lines.push(line);
  }
  return lines;
}

describe("plantuml-includes.json (the bundled engine)", () => {
  // the engine keeps a standard library once it has loaded it, so only one case may ask for one
  it("has one standard library case", () => {
    expect(table.filter((c) => c.source.includes("!include <")).length).toBe(1);
  });

  for (const c of table) {
    it(c.name, async () => {
      requests = [];
      await new Promise((resolve) => {
        const done = () => setTimeout(resolve, 50);
        renderToString(c.source.split("\n"), done, done, {});
      });
      expect(askedLines(c.source, requests)).toEqual(c.includes);
      // nothing is ever fetched: a network address is not asked for
      expect(requests.some((r) => /^https?:/.test(r))).toBe(false);
    });
  }
});
