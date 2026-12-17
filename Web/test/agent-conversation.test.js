// @vitest-environment jsdom
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import DOMPurify from "dompurify";
import morphdom from "morphdom";
import { describe, expect, it } from "vitest";
import { PreviewDocument } from "../src/preview-doc.js";
import { sanitize } from "../src/sanitize.js";

// A saved conversation with the agent (docs/02, "Konverzace s agentem") holds one callout per message. The notes of
// Fixtures/Conformance/note62-extras.json (section "Agent conversation: …") are what the export writes for a
// message full of Markdown and raw HTML that tries to break out of its callout, hide the rest or fake a callout.
// What the user sees is the DOM of the preview after rendering and DOMPurify (as the app does it): the callouts
// of the messages in order, the steps visible, and nothing but the heading outside of the callouts
// (MarkdownKitTests counts the same callouts for the editor).
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const extras = JSON.parse(fs.readFileSync(path.join(root, "Fixtures/Conformance/note62-extras.json"), "utf8"));
const notes = extras.filter((example) => example.section.startsWith("Agent conversation: "));

const morphOptions = { onBeforeElUpdated: (from, to) => !from.isEqualNode(to) };
const deps = { sanitize: (html) => sanitize(DOMPurify, html, { RETURN_DOM_FRAGMENT: true }), morphdom, morphOptions };

function show(markdown) {
  const host = document.createElement("div");
  document.body.append(host);
  new PreviewDocument(host, deps).update(markdown, { notePath: "Note.md" });
  return host;
}

describe("saved conversations in the preview", () => {
  it("has the notes of the export", () => {
    expect(notes.length).toBeGreaterThan(70);
  });

  it.each(notes.map((note) => [note.section.slice("Agent conversation: ".length), note.markdown]))(
    "%s: the callouts of the two messages, the step visible, nothing else",
    (_name, markdown) => {
      const host = show(markdown);
      const callouts = [...host.querySelectorAll(".callout")];
      expect(callouts.map((el) => [...el.classList].find((c) => c.startsWith("callout-")))).toEqual([
        "callout-you",
        "callout-agent",
      ]);
      // no callout inside another, and no element that fakes one
      expect(callouts.every((el) => el.parentElement === host || !el.parentElement.closest(".callout"))).toBe(true);
      expect(host.querySelectorAll("[data-callout]").length).toBe(callouts.length);
      // a marked text of the message is never hidden
      if (markdown.includes("HIDDENZZ")) expect(host.textContent).toContain("HIDDENZZ");
      const [, agent] = callouts;
      expect(agent.textContent).toContain("Answer");
      expect(agent.textContent).toContain("Searched for “<textarea>”");
      // outside of the callouts: the heading (and the properties of the frontmatter)
      const outside = [...host.children].filter((el) => !el.classList.contains("callout"));
      expect(outside.every((el) => /^(H1|DIV|SECTION|TABLE|DL|UL)$/.test(el.tagName))).toBe(true);
      const loose = outside.map((el) => el.textContent.trim()).filter((text) => text !== "");
      expect(loose.filter((text) => !text.includes("Conversation with") && !/agent-conversation/.test(text))).toEqual([]);
      host.remove();
    },
  );
});
