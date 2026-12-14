// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { grammar, tokenRegExp } from "../src/task-grammar.js";
import { dueText, formatDay, formatTime, markOverdue, repeatText } from "../src/hydrate.js";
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
    expect(render("- [x] a done:2026-12-10.\n")).toContain('<span class="chip chip-done" data-date="2026-12-10">2026-12-10</span>.');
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
  const labels = { today: "Dnes", tomorrow: "Zítra", locale: "cs-CZ" };
  it("says today and tomorrow, else the day and month, and keeps the time", () => {
    expect(dueText("2026-12-10", undefined, "2026-12-10", labels)).toBe("Dnes");
    expect(dueText("2026-12-11", "07:00", "2026-12-10", labels)).toBe("Zítra 7:00");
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
    expect(root.querySelector(".chip-date").textContent).toBe("Zítra 7:00");
  });
});

describe("time and day in the locale", () => {
  // The narrow no-break space of newer ICU before AM and PM is a plain space here.
  const plain = (text) => text.replace(/[\u202f\u00a0]/g, " ");
  it("writes a time the way the locale does, 12 or 24 hours", () => {
    expect(formatTime("15:05", { locale: "cs-CZ" })).toBe("15:05");
    expect(formatTime("09:30", { locale: "cs-CZ" })).toBe("9:30");
    expect(plain(formatTime("15:05", { locale: "en-US" }))).toBe("3:05 PM");
    expect(plain(formatTime("09:30", { locale: "en-US" }))).toBe("9:30 AM");
    expect(formatTime("15:05", { locale: "en-GB" })).toBe("15:05");
  });
  it("follows the clock the person chose, whatever the locale prefers", () => {
    expect(formatTime("15:05", { locale: "en-US", hourCycle: "h23" })).toBe("15:05");
    expect(plain(formatTime("15:05", { locale: "cs-CZ", hourCycle: "h12" }))).toMatch(/^3:05 ?(odp\.|PM)/);
  });
  it("leaves text that is not a time and falls back for a locale it does not know", () => {
    expect(formatTime("soon", { locale: "cs-CZ" })).toBe("soon");
    expect(formatTime("25:00", { locale: "cs-CZ" })).toBe("25:00");
    expect(formatTime("15:05", { locale: "not a locale!" })).toMatch(/15|3/);
  });
  it("writes a day in the order of the locale", () => {
    expect(plain(formatDay("2026-12-10", { locale: "cs-CZ" }))).toBe("10. 12. 2026");
    expect(formatDay("2026-12-10", { locale: "en-US" })).toBe("12/10/2026");
    expect(formatDay("2026-12-10", { locale: "en-GB" })).toBe("10/12/2026");
    expect(formatDay("nonsense", { locale: "en-US" })).toBe("nonsense");
  });
  it("words the time of a due date by the locale", () => {
    expect(plain(dueText("2026-12-11", "15:05", "2026-12-10", { today: "Today", tomorrow: "Tomorrow", locale: "en-US" }))).toBe("Tomorrow 3:05 PM");
    expect(dueText("2026-12-11", "15:05", "2026-12-10", { today: "Today", tomorrow: "Tomorrow", locale: "en-GB" })).toBe("Tomorrow 15:05");
  });
  it("words the completion date and the repeat of a task, and keeps the token without labels", () => {
    const labels = {
      locale: "cs-CZ",
      "repeat.week": "Každý týden",
      "repeat.week.one": "Každý %d týden",
      "repeat.week.few": "Každé %d týdny",
      "repeat.week.other": "Každých %d týdnů",
      "repeat.weekdays": "Každý týden: %@",
      "repeat.weekday.mon": "Po",
      "repeat.weekday.thu": "Čt",
    };
    expect(repeatText("every week", labels)).toBe("Každý týden");
    expect(repeatText("Every 2 weeks", labels)).toBe("Každé 2 týdny");
    expect(repeatText("every 5 weeks", labels)).toBe("Každých 5 týdnů");
    expect(repeatText("every mon,thu", labels)).toBe("Každý týden: Po, Čt");
    expect(repeatText("every mon,fri", labels)).toBeNull();
    expect(repeatText("every month", labels)).toBeNull();
    expect(repeatText("every week", {})).toBeNull();
    // The plural form follows the language of the texts (`repeatLocale`), not the locale of the dates.
    const mixed = { ...labels, locale: "en-US", repeatLocale: "cs" };
    expect(repeatText("every 2 weeks", mixed)).toBe("Každé 2 týdny");
    expect(repeatText("every 5 weeks", mixed)).toBe("Každých 5 týdnů");
    // without `repeatLocale` the locale of the dates decides (English has no "few")
    expect(repeatText("every 2 weeks", { ...labels, locale: "en-US" })).toBe("Každých 2 týdnů");
    const html = render("- [x] a every 2 weeks every mon,thu done:2026-12-10\n");
    const root = document.createElement("div");
    root.innerHTML = html;
    markOverdue(root, "2026-12-10");
    expect(root.querySelector(".chip-repeat").textContent).toBe("every 2 weeks");
    markOverdue(root, "2026-12-10", "", labels);
    expect(root.querySelector(".chip-repeat").textContent).toBe("Každé 2 týdny");
    expect(root.querySelector(".chip-done").textContent).toBe("10. 12. 2026");
  });
});
