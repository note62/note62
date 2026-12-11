import { describe, expect, it } from "vitest";
import { prepare } from "../src/render.js";
import { frontmatterLength } from "../src/util.js";

/** The straightforward version that splits the whole note into lines (what the prototype did). */
function reference(text) {
  let src = text.replace(/^﻿/, "").replace(/\r\n?/g, "\n");
  const lines0 = src.split("\n");
  let n = 0;
  if (lines0[0] === "---") {
    for (let i = 1; i < lines0.length; i++) {
      if (lines0[i] === "---" || lines0[i] === "...") {
        n = i + 1;
        break;
      }
    }
  }
  let frontmatter = null;
  if (n > 0) {
    frontmatter = lines0.slice(1, n - 1).join("\n");
    src = "\n".repeat(n) + lines0.slice(n).join("\n");
  }
  return { body: src, frontmatter, frontmatterLines: n };
}

describe("prepare", () => {
  const cases = [
    "",
    "text",
    "---\na: b\n---\ntext",
    "---\na: b\n---\n",
    "---\na: b\n---",
    "---\n---\ntext",
    "---\n...\ntext",
    "---\na: b\n",
    "---",
    "---\n",
    "--- \na\n---\n",
    "\n---\na\n---\n",
    "---\r\na: b\r\n---\r\ntext\r\n",
    "﻿---\na: b\n---\ntext",
    "﻿text\r\nmore\rlast",
    "---\na\n---\n---\nb\n---\n",
    "---\n\n\n---\nx",
    "-----\na\n---\n",
  ];

  it("matches the line-splitting reference", () => {
    for (const text of cases) expect(prepare(text), JSON.stringify(text)).toEqual(reference(text));
  });

  it("matches the reference for random notes", () => {
    let seed = 12345;
    const rnd = () => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff;
    const parts = ["---", "...", "a: b", "", "text", "- [ ] x", "\r", "﻿"];
    for (let i = 0; i < 500; i++) {
      const lines = Array.from({ length: Math.floor(rnd() * 8) }, () => parts[Math.floor(rnd() * parts.length)]);
      const text = lines.join(rnd() < 0.3 ? "\r\n" : "\n");
      expect(prepare(text), JSON.stringify(text)).toEqual(reference(text));
      expect(frontmatterLength(text)).toBe(reference(text).frontmatterLines);
    }
  });

  it("does not split a long note into lines when it has no frontmatter", () => {
    const long = "odstavec\n".repeat(200_000);
    const t = performance.now();
    for (let i = 0; i < 20; i++) prepare(long);
    expect(performance.now() - t).toBeLessThan(200);
  });
});
