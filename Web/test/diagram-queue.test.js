// @vitest-environment jsdom
import { describe, expect, it, vi } from "vitest";

vi.mock("mermaid", () => ({
  default: {
    initialize() {},
    async render(id, src) {
      return { svg: `<svg data-src="${src.length}"></svg>` };
    },
  },
}));

const { hydrateDiagrams, setTheme, whenIdle } = await import("../src/diagrams.js");

function placeholder(hash, src) {
  const el = document.createElement("div");
  el.className = "diagram";
  el.dataset.kind = "mermaid";
  el.dataset.hash = hash;
  el.innerHTML = `<div class="diagram-body"><pre class="diagram-pending"><code></code></pre></div>`;
  el.querySelector("code").textContent = src;
  return el;
}

describe("diagram queue robustness", () => {
  it("a forged data-hash (quotes, brackets) neither throws nor blocks later diagrams", async () => {
    setTheme("light", {});
    const root = document.createElement("div");
    const forged = placeholder('x"] , [y', "graph F");
    const good = placeholder("abc123-3", "graph G");
    root.append(forged, good);
    document.body.append(root);
    await expect(hydrateDiagrams(root)).resolves.toBeDefined();
    await whenIdle();
    expect(good.querySelector("svg")).not.toBeNull();
    expect(forged.querySelector("svg")).toBeNull(); // never rendered
  });

  it("an exception while applying a result does not poison the queue", async () => {
    setTheme("dark", {});
    const root = document.createElement("div");
    const a = placeholder("aaa-1", "graph A");
    root.append(a);
    document.body.append(root);
    const errors = vi.spyOn(console, "error").mockImplementation(() => {});
    await hydrateDiagrams(root, () => {
      throw new Error("apply failed");
    });
    await whenIdle();
    const b = placeholder("bbb-1", "graph B");
    root.append(b);
    await hydrateDiagrams(root);
    await whenIdle();
    expect(b.querySelector("svg")).not.toBeNull();
    errors.mockRestore();
  });
});
