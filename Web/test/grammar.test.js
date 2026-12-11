// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { grammar, tokenRegExp } from "../src/task-grammar.js";
import { markOverdue } from "../src/hydrate.js";
import { render } from "./helpers.js";

describe("shared task grammar (task-grammar.json, the same cases run in the Swift selftest)", () => {
  for (const [token, text, expected] of grammar.cases) {
    it(`${token}: ${JSON.stringify(text)}`, () => {
      const re = tokenRegExp(token);
      const g = new RegExp(re.source, re.flags + "g");
      expect([...text.matchAll(g)].map((m) => m[0])).toEqual(expected);
    });
  }

  it("the renderer follows the grammar: done: followed by punctuation is a chip", () => {
    expect(render("- [x] a done:2026-12-10.\n")).toContain('<span class="chip chip-done">2026-12-10</span>.');
    expect(render("- [x] a done:2026-99-99\n")).not.toContain("chip-done");
  });
});

describe("overdue marking", () => {
  const html = (today) => {
    const root = document.createElement("div");
    root.innerHTML = render("- [x] Rodič @2026-12-01\n  - [ ] Podúkol @2026-12-01\n  - [x] Hotový podúkol @2026-12-01\n- [ ] Budoucí @2026-12-20\n");
    markOverdue(root, today);
    return [...root.querySelectorAll(".chip-date")].map((e) => e.classList.contains("overdue"));
  };
  it("looks at the nearest task, not at an ancestor", () => {
    // parent done (not overdue), open subtask overdue, done subtask not, future task not
    expect(html("2026-12-10")).toEqual([false, true, false, false]);
  });
});
