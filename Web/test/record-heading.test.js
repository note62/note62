// @vitest-environment jsdom
// The heading of the record of a habit is shown as a word of the app (docs/07); ids and links keep `!record`.
import DOMPurify from "dompurify";
import morphdom from "morphdom";
import { describe, expect, it } from "vitest";
import { PreviewDocument } from "../src/preview-doc.js";
import { renderMarkdown } from "../src/render.js";
import { sanitize } from "../src/sanitize.js";
import { sourcePosition } from "../src/selection.js";

const labels = { habitRecord: "Záznam" };
const habit = "---\nhabit: 3\n---\n";
const body = "${toc}\n\n## !record\n\n- 2026-12-01\n\n[again](#record)\n";

const html = (text) => {
  const root = document.createElement("div");
  root.innerHTML = renderMarkdown(text, { labels });
  return root;
};

describe("the record heading of a habit", () => {
  it("is shown translated, in the heading and the table of contents, with the same id", () => {
    const root = html(habit + body);
    const heading = root.querySelector("h2");
    expect(heading.textContent).toBe("Záznam");
    expect(heading.id).toBe(html(body).querySelector("h2").id);
    expect(root.querySelector("nav a").textContent).toBe("Záznam");
  });

  it("stays as written in a note without the key, in code and with more words", () => {
    expect(html(body).querySelector("h2").textContent).toBe("!record");
    expect(html(habit + "```\n## !record\n```\n").textContent).toContain("## !record");
    expect(html(habit + "## !record of May\n").querySelector("h2").textContent).toBe("!record of May");
  });

  it("follows the key while the note is edited", () => {
    const root = document.createElement("div");
    document.body.append(root);
    const doc = new PreviewDocument(root, {
      sanitize: (h) => sanitize(DOMPurify, h, { RETURN_DOM_FRAGMENT: true }),
      morphdom,
    });
    const env = { labels };
    for (const [text, shown] of [[body, "!record"], [habit + body, "Záznam"], [body, "!record"]]) {
      doc.update(text, env);
      expect(root.querySelector("h2").textContent).toBe(shown);
    }
  });

  it("puts a click on the translated word outside `!record` in the source", () => {
    const options = { labels, lineMarks: true };
    const root = html(habit + "## !record\n");
    const template = document.createElement("template");
    template.innerHTML = renderMarkdown(habit + "## !record\n", { ...options, srcPos: true });
    const node = root.querySelector("h2").firstChild;
    expect(sourcePosition(node, 0, template.content).column).toBe(3);
    expect(sourcePosition(node, node.data.length, template.content).column).toBe(10);
  });
});
