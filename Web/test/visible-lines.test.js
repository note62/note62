// @vitest-environment jsdom
import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { visibleWords } from "../src/selection.js";
import { render } from "./helpers.js";

// What the page shows of every source line, against the fixtures that the editor is tested with as well
// (Packages/EditorKit/Tests/EditorKitTests/VisibleLinesFixtureTests.swift): the two have to agree on the words of a
// line, because a click in the page is turned into a word of the source line.

const fixtures = JSON.parse(fs.readFileSync(path.join(process.cwd(), "test/fixtures/visible-lines.json"), "utf8"));

describe("the words of a line, as the page shows them", () => {
  for (const { name, doc, env, words } of fixtures.documents) {
    it(name, () => {
      document.body.innerHTML = `<main id="content">${render(doc, { lineMarks: true, ...(env || {}) })}</main>`;
      const shown = visibleWords(document.getElementById("content"));
      for (const [line, expected] of Object.entries(words)) {
        expect(shown.get(Number(line)) || [], `line ${line} of ${JSON.stringify(doc)}`).toEqual(expected);
      }
    });
  }
});
