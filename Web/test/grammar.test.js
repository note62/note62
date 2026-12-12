// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { grammar, tokenRegExp } from "../src/task-grammar.js";
import { dueText, markOverdue } from "../src/hydrate.js";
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

describe("overdue marking with a time", () => {
  const chip = (due) => {
    const root = document.createElement("div");
    root.innerHTML = `<ul><li class="task task-open"><span class="chip chip-date" data-date="${due.slice(0, 10)}"${due.length > 10 ? ` data-time="${due.slice(11)}"` : ""}>${due}</span></li></ul>`;
    return (today, time) => {
      markOverdue(root, today, time);
      return root.querySelector(".chip-date").classList.contains("overdue");
    };
  };
  it("a due time that has come is overdue today, not before", () => {
    const evening = chip("2026-12-11 20:00");
    expect(evening("2026-12-11", "19:59")).toBe(false);
    expect(evening("2026-12-11", "20:00")).toBe(true);
    expect(evening("2026-12-11", "21:00")).toBe(true);
    expect(evening("2026-12-10", "21:00")).toBe(false);
  });
  it("a date alone is today the whole day, and without a known time nothing changes", () => {
    expect(chip("2026-12-11")("2026-12-11", "23:59")).toBe(false);
    expect(chip("2026-12-11")("2026-12-12", "00:00")).toBe(true);
    expect(chip("2026-12-11 08:00")("2026-12-11", "")).toBe(false);
  });
});

describe("due date text", () => {
  const labels = { today: "Dnes", tomorrow: "Zítra" };
  it("says today and tomorrow, else the day and month, and keeps the time", () => {
    expect(dueText("2026-12-10", undefined, "2026-12-10", labels)).toBe("Dnes");
    expect(dueText("2026-12-11", "07:00", "2026-12-10", labels)).toBe("Zítra 07:00");
    expect(dueText("2026-12-20", undefined, "2026-12-10", labels)).toMatch(/20/);
    expect(dueText("2027-01-05", undefined, "2026-12-10", labels)).toMatch(/2027/);
    expect(dueText("2026-12-20", undefined, "2026-12-10", labels)).not.toMatch(/2026-/);
  });
  it("leaves a chip without a date of its own as it is, never turns it into undefined", () => {
    const root = document.createElement("div");
    root.innerHTML = '<div class="view-card"><span class="chip chip-date">soon</span></div>';
    markOverdue(root, "2026-12-10", "", labels);
    expect(root.querySelector(".chip-date").textContent).toBe("soon");
    expect(root.querySelector(".chip-date").classList.contains("overdue")).toBe(false);
  });
  it("does not mark the due date of a done or cancelled board card as overdue", () => {
    const root = document.createElement("div");
    const chip = '<span class="chip chip-date" data-date="2026-12-01">2026-12-01</span>';
    root.innerHTML = `<div class="view-card task-done">${chip}</div><div class="view-card task-cancelled">${chip}</div><div class="view-card task-open">${chip}</div>`;
    markOverdue(root, "2026-12-10");
    expect([...root.querySelectorAll(".chip-date")].map((el) => el.classList.contains("overdue"))).toEqual([false, false, true]);
  });
  it("rewrites the chips of a note when the labels are known, not without them", () => {
    const root = document.createElement("div");
    root.innerHTML =
      '<ul><li class="task task-open"><span class="chip chip-date" data-date="2026-12-11" data-time="07:00">2026-12-11 07:00</span></li></ul>';
    markOverdue(root, "2026-12-10");
    expect(root.querySelector(".chip-date").textContent).toBe("2026-12-11 07:00");
    markOverdue(root, "2026-12-10", "", labels);
    expect(root.querySelector(".chip-date").textContent).toBe("Zítra 07:00");
  });
});
