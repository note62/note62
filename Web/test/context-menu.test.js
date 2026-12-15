// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { describeContext, viewTaskRef } from "../src/context-menu.js";
import { render } from "./helpers.js";

function page(html) {
  const d = document.implementation.createHTMLDocument("t");
  d.body.innerHTML = html;
  return d;
}

describe("describeContext", () => {
  const d = page(
    render(
      "# Nadpis\n\n- [ ] otevřený\n- [@] rozpracovaný\n- [x] hotový\n- [-] zrušený\n- [~] odložený\n- obyčejná položka\n\n" +
        "[[Cíl#Sekce]] [web](https://example.com/a) ![](img.png)\n\n> - [ ] v citaci\n",
      { links: { Cíl: "Cíl.md" } },
    ),
  );
  const at = (selector) => d.querySelector(selector);

  it("knows the state and the line of a task, over its text as well as over its circle", () => {
    const items = [...d.querySelectorAll("li.task")];
    expect(items.map((li) => describeContext(li, {}, "").task?.state)).toEqual(["open", "progress", "done", "cancelled", "postponed", "open"]);
    const first = items[0];
    expect(describeContext(first.querySelector("button.task-circle"), {}, "").task).toEqual({ state: "open", line: 2 });
    expect(describeContext(first, {}, "").task).toEqual({ state: "open", line: 2 });
  });

  it("does not take a plain list item for a task", () => {
    const plain = [...d.querySelectorAll("li")].find((li) => li.textContent.includes("obyčejná"));
    expect(describeContext(plain, {}, "").task).toBeUndefined();
  });

  it("ignores a forged task state", () => {
    const forged = page('<ul><li class="task" data-task="evil" data-line="1"><button class="task-circle"></button>x</li></ul>');
    expect(describeContext(forged.querySelector("li"), {}, "").task).toBeUndefined();
  });

  it("gives no task for an item without a circle (hand-written HTML)", () => {
    const forged = page('<ul><li class="task" data-task="open" data-line="1">x</li></ul>');
    expect(describeContext(forged.querySelector("li"), {}, "").task).toBeUndefined();
  });

  it("does not offer tasks of an embedded note (they cannot be changed from here)", () => {
    const embedded = page('<div class="transclusion"><ul><li class="task" data-task="open" data-line="1"><button class="task-circle"></button>x</li></ul></div>');
    expect(describeContext(embedded.querySelector("li"), {}, "").task).toBeUndefined();
  });

  it("describes links of a note and external links", () => {
    expect(describeContext(at("a.wikilink"), {}, "").link).toMatchObject({ target: "Cíl", path: "Cíl.md", fragment: "Sekce" });
    expect(describeContext(at("a[data-external]"), {}, "").link).toEqual({ url: "https://example.com/a" });
  });

  it("names a Markdown link and an embedded file by their resolved path", () => {
    const d2 = page(
      render("[Other](Other.md#Sek) ![[a.zip]]\n", { links: { "a.zip": "files/a.zip" }, notes: {} }),
    );
    const md = d2.querySelector("a.md-link");
    const fromMd = describeContext(md, {}, "").link;
    expect(fromMd.path).toBe("Other.md");
    expect(fromMd.target).toBe("Other");
    expect(fromMd.fragment).toBe("Sek");
    const file = d2.querySelector("a.embed-file");
    expect(file).not.toBeNull();
    expect(describeContext(file, {}, "").link).toEqual({ target: "files/a.zip", path: "files/a.zip", fragment: "" });
  });

  it("offers no link for anchors inside the page, unresolved or empty links and plain anchors", () => {
    const d2 = page(
      '<a class="wikilink self" href="#sekce" data-fragment="Sekce">x</a><a class="wikilink unresolved" data-target="">y</a>' +
        '<sup><a href="#fn1">1</a></sup><a href="https://e.com">raw</a><a class="md-link" data-path="">z</a>',
    );
    for (const a of d2.querySelectorAll("a")) expect(describeContext(a, {}, "").link).toBeUndefined();
  });

  it("keeps an unresolved wikilink that has a name, so the host can try to resolve it", () => {
    const d2 = page('<a class="wikilink unresolved" data-target="Nic" data-fragment="">x</a>');
    expect(describeContext(d2.querySelector("a"), {}, "").link).toEqual({ target: "Nic", path: null, fragment: "" });
  });

  it("does not turn tags into links", () => {
    const d2 = page('<span class="tag">#kolo</span>');
    expect(describeContext(d2.querySelector(".tag"), {}, "").link).toBeUndefined();
  });

  it("describes an image, a selection and the block line", () => {
    const image = at("img");
    expect(image).not.toBeNull();
    const context = describeContext(image, {}, "vybraný text");
    expect(context.image).toContain("img.png");
    expect(context.selection).toBe(true);
    expect(describeContext(image, {}, "").selection).toBe(false);
    expect(context.line).toBeGreaterThanOrEqual(0);
  });
});

describe("tasks of a ```tasks block", () => {
  const html =
    '<div class="tasks-block"><ul class="tasks-view"><li class="task task-done" data-task="done" data-task-block="k" data-task-index="1">' +
    '<button class="task-circle" data-state="done"></button><span class="task-text">b</span></li></ul></div>';
  const taskViews = { k: { items: [{ path: "A.md", line: 3, source: "- [ ] a" }, { path: "B.md", line: 7, source: "- [x] b" }] } };

  it("takes the note and the line from what Swift supplied, never from the DOM", () => {
    const d = page(html);
    const li = d.querySelector("li");
    expect(viewTaskRef(li, taskViews)).toEqual({ path: "B.md", line: 7, source: "- [x] b" });
    expect(describeContext(li, { taskViews }, "").task).toEqual({ state: "done", path: "B.md", line: 7, source: "- [x] b" });
  });

  it("gives no task when Swift does not know the block", () => {
    const li = page(html).querySelector("li");
    expect(describeContext(li, { taskViews: {} }, "").task).toBeUndefined();
    expect(describeContext(li, {}, "").task).toBeUndefined();
    expect(viewTaskRef(li, { k: { items: [{ path: 5, line: 1 }] } })).toBeNull();
  });
});

describe("notes of a view block", () => {
  const html = '<div class="view-block" data-view-block="b"><a class="view-note" href="note62://vault/A/B.md" data-view-note="1">B</a></div>';
  const viewBlocks = { b: { notes: ["X.md", "A/B.md"] } };

  it("takes the note from what Swift supplied", () => {
    const a = page(html).querySelector("a");
    expect(describeContext(a, { viewBlocks }, "").link).toEqual({ target: "A/B", path: "A/B.md", fragment: "" });
  });

  it("offers nothing when Swift does not know the block or the index", () => {
    const a = page(html).querySelector("a");
    expect(describeContext(a, { viewBlocks: {} }, "").link).toBeUndefined();
    expect(describeContext(a, {}, "").link).toBeUndefined();
    expect(describeContext(a, { viewBlocks: { b: { notes: ["X.md"] } } }, "").link).toBeUndefined();
  });
});
