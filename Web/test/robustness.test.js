import { describe, expect, it } from "vitest";
import { localISODate, own } from "../src/util.js";
import { render } from "./helpers.js";

describe("lookup tables fed by user text (prototype pollution)", () => {
  const names = ["constructor", "__proto__", "toString", "hasOwnProperty", "valueOf"];

  it("own() ignores inherited members", () => {
    for (const n of names) expect(own({}, n)).toBeUndefined();
    expect(own({ a: 1 }, "a")).toBe(1);
    expect(own(undefined, "a")).toBeUndefined();
  });

  it("wikilinks and embeds with Object.prototype names stay unresolved and do not throw", () => {
    const text = names.map((n) => `[[${n}]] ![[${n}]] ![[${n}.png]]`).join("\n\n");
    const html = render(text, { links: { real: "real.md" }, notes: {}, noteLinks: {}, labels: {} });
    expect(html).toContain("wikilink unresolved");
    expect(html).not.toContain("note62://vault/function");
  });

  it("an own key named like a prototype member still works when Swift really sends it", () => {
    const links = JSON.parse('{"constructor": "c.md", "__proto__": "p.md"}');
    const html = render("[[constructor]] [[__proto__]]", { links });
    expect(html).toContain('href="note62://vault/c.md"');
    expect(html).toContain('href="note62://vault/p.md"');
  });

  it("callout types, task views and labels with such names", () => {
    for (const n of names) {
      expect(() => render(`> [!${n}] T\n> x`, { labels: {} })).not.toThrow();
      if (/^[A-Za-z]/.test(n)) expect(render(`> [!${n}]\n> x`)).toContain("callout-note"); // "__proto__" is not a callout type at all
      expect(() => render("```tasks\nview: " + n + "\n```\n", { taskViews: {} })).not.toThrow();
    }
  });

  it("a transcluded note named like a prototype member", () => {
    const html = render("![[constructor]]", { links: { constructor: "constructor.md" }, notes: {} });
    expect(html).toContain("wikilink unresolved embed");
  });
});

describe("today (time zones)", () => {
  it("localISODate uses the local calendar, not UTC", () => {
    // 00:30 local time: toISOString() would say the previous day in any zone east of UTC
    const d = new Date(2026, 11, 10, 0, 30);
    expect(localISODate(d)).toBe("2026-12-10");
    expect(localISODate(new Date(2026, 0, 5, 23, 59))).toBe("2026-01-05");
  });
});
