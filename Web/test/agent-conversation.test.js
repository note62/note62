import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { renderMarkdown } from "../src/render.js";

// A saved conversation with the agent (docs/02, "Konverzace s agentem") holds one callout per message. The notes of
// Fixtures/Conformance/note62-extras.json (section "Agent conversation: …") are what the export writes for a
// message full of Markdown that tries to break out of its callout; the preview must draw exactly the callouts of
// the messages, in order, whatever the message holds (MarkdownKitTests counts the same for the editor).
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const extras = JSON.parse(fs.readFileSync(path.join(root, "Fixtures/Conformance/note62-extras.json"), "utf8"));
const notes = extras.filter((example) => example.section.startsWith("Agent conversation: "));

describe("saved conversations in the preview", () => {
  it("has the notes of the export", () => {
    expect(notes.length).toBeGreaterThan(40);
  });

  it.each(notes.map((note) => [note.section.slice("Agent conversation: ".length), note.markdown]))(
    "%s: one callout for the question and one for the answer, and nothing else",
    (_name, markdown) => {
      const html = renderMarkdown(markdown, { notePath: "Note.md" });
      const types = [...html.matchAll(/<(?:div|details) class="callout callout-(\w+)/g)].map((match) => match[1]);
      expect(types).toEqual(["you", "agent"]);
    },
  );
});
