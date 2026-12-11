import { describe, expect, it } from "vitest";
import { applyPatch, validTheme } from "../src/bridge.js";

describe("applyPatch", () => {
  const patch = (over = {}) => ({ from: 2, to: 4, insert: "XY", baseLength: 6, baseRev: 3, ...over });

  it("replaces the range", () => {
    expect(applyPatch("abcdef", patch(), 3)).toBe("abXYef");
    expect(applyPatch("abcdef", patch({ from: 6, to: 6, insert: "!" }), 3)).toBe("abcdef!");
    expect(applyPatch("abcdef", patch({ from: 0, to: 6, insert: "" }), 3)).toBe("");
  });

  it("asks for the whole text when the page holds another text or revision", () => {
    expect(() => applyPatch("abcdef", patch({ baseLength: 7 }), 3)).toThrow("resync");
    expect(() => applyPatch("abcdef", patch(), 4)).toThrow("resync");
    expect(() => applyPatch("abcdef", patch(), null)).toThrow("resync");
  });

  it("rejects malformed patches", () => {
    for (const bad of [undefined, null, 5, "x", patch({ from: -1 }), patch({ from: 5, to: 4 }), patch({ to: 7 }), patch({ from: 1.5 }), patch({ insert: 3 }), patch({ from: "2" })]) {
      expect(() => applyPatch("abcdef", bad, 3)).toThrow("resync");
    }
  });
});

describe("validTheme", () => {
  it("accepts colours, lengths and font lists under --n62-", () => {
    for (const [name, value] of [
      ["--n62-bg", "#ffffff"],
      ["--n62-accent", "rgb(10, 100, 214)"],
      ["--n62-muted", "rgba(0,0,0,0.5)"],
      ["--n62-font", '-apple-system, "SF Pro Text", sans-serif'],
      ["--n62-radius", "calc(4px + 0.2em)"],
      ["--n62-code-bg", "color-mix(in srgb, #fff 90%, #000)"],
      ["--n62-fg", "var(--n62-text)"],
    ]) {
      expect(validTheme(name, value), `${name}: ${value}`).toBe(true);
    }
  });

  it("rejects other names and values that could carry more than a value", () => {
    for (const [name, value] of [
      ["--bg", "#fff"],
      ["color", "red"],
      ["--n62-", "x"],
      ["--n62-BG", "x"],
      ["--n62-x", "red; background: url(x)"],
      ["--n62-x", "url(note62://vault/a.png)"],
      ["--n62-x", "URL (x)"],
      ["--n62-x", "red } body { display: none"],
      ["--n62-x", "red !important"],
      ["--n62-x", "</style>"],
      ["--n62-x", "@import"],
      ["--n62-x", "a\\b"],
      ["--n62-x", ""],
      ["--n62-x", "x".repeat(201)],
      ["--n62-x", 5],
      [5, "x"],
      ["--n62-x", "env(safe-area-inset-top)"],
    ]) {
      expect(validTheme(name, value), `${name}: ${value}`).toBe(false);
    }
  });
});
