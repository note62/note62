import { describe, expect, it } from "vitest";
import { render } from "./helpers.js";

const dates = (html) => (html.match(/class="chip chip-date"/g) || []).length;

describe("first date wins across the whole task (docs/07)", () => {
  it("a second date after formatted text stays plain text", () => {
    const h = render("- [ ] **@2026-12-11** pak @2026-12-12\n");
    expect(dates(h)).toBe(1);
    expect(h).toContain('data-date="2026-12-11"');
    expect(h).toContain("@2026-12-12");
  });

  it("the date may sit in a link or emphasis and a later plain one is text", () => {
    const h = render("- [ ] [odkaz @2026-12-11](https://example.com) a *kurzíva* @2026-12-13\n");
    expect(dates(h)).toBe(1);
    expect(h).toContain("@2026-12-13");
  });

  it("every task has its own count (subtasks, next items)", () => {
    const h = render("- [ ] a @2026-12-11\n  - [ ] b @2026-12-12\n- [ ] c @2026-12-13\n");
    expect(dates(h)).toBe(3);
  });

  it("other tokens are not limited by the docs (no first-wins rule): both priorities show", () => {
    const h = render("- [ ] **a !** b !!\n");
    expect((h.match(/chip-priority/g) || []).length).toBe(2);
  });
});
