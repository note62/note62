// @vitest-environment jsdom
import fs from "node:fs";
import { describe, expect, it, vi } from "vitest";
import { FIXTURE, generateCorpus, KNOWN, serialize, sourcePositionProblems } from "../scripts/visible-corpus.mjs";
import { renderMarkdown } from "../src/render.js";
import { visibleWords } from "../src/selection.js";

// The generated corpus is what the renderer gives now (like `bundle:check`): a change of the renderer that moves the words
// of a line makes it out of date, and the editor is tested against a corpus that no longer says what the page shows.

describe("the generated corpus of the words of a line", () => {
  it("is what the renderer and the page give now (node scripts/visible-corpus.mjs makes it again)", () => {
    vi.spyOn(console, "warn").mockImplementation(() => {});
    const current = serialize(generateCorpus(renderMarkdown, visibleWords, document));
    expect(fs.readFileSync(FIXTURE, "utf8") === current, "run `node scripts/visible-corpus.mjs` in Web/").toBe(true);
  });

  it("is made of enough documents, each with the words of every one of its lines", () => {
    const corpus = JSON.parse(fs.readFileSync(FIXTURE, "utf8"));
    expect(corpus.documents.length).toBeGreaterThanOrEqual(300);
    for (const { doc, words } of corpus.documents) expect(words).toHaveLength(doc.split("\n").length - 1);
    expect(corpus.known.length).toBeGreaterThanOrEqual(8);
    for (const known of corpus.known) expect(known.reason.length).toBeGreaterThan(20);
  });

  it("keeps its invariant: every displayed character with a position is the character of the source there", () => {
    vi.spyOn(console, "warn").mockImplementation(() => {});
    const corpus = JSON.parse(fs.readFileSync(FIXTURE, "utf8"));
    let checked = 0;
    const problems = [];
    for (const doc of [...corpus.documents.map((d) => d.doc), ...KNOWN.map((k) => k.doc)]) {
      const result = sourcePositionProblems(doc, renderMarkdown, document);
      checked += result.checked;
      problems.push(...result.problems);
    }
    expect(problems.slice(0, 3)).toEqual([]);
    expect(checked).toBeGreaterThan(3000);
  });
});
