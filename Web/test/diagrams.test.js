// @vitest-environment jsdom
import { beforeEach, describe, expect, it, vi } from "vitest";

const calls = [];
vi.mock("mermaid", () => ({
  default: {
    theme: "default",
    initialize(cfg) {
      this.theme = cfg.theme;
      this.config = cfg;
    },
    async render(id, src) {
      const theme = this.theme;
      await new Promise((r) => setTimeout(r, 5)); // a render takes time: themes can change meanwhile
      calls.push({ src, theme });
      if (src.includes("FILLED")) {
        return {
          svg:
            `<svg id="${id}"><g class="node"><rect style="fill:#000080" x="0" y="0" width="60" height="30"/>` +
            `<g class="label"><foreignObject width="40" height="20"><div xmlns="http://www.w3.org/1999/xhtml"><span style="color:#131300">navy</span></div></foreignObject></g></g></svg>`,
        };
      }
      return { svg: `<svg data-theme="${theme}" data-src="${src.length}"></svg>` };
    },
  },
}));

const { hydrateDiagrams, setTheme, whenIdle, mermaidConfig } = await import("../src/diagrams.js");

function placeholder(hash, src) {
  const el = document.createElement("div");
  el.className = "diagram";
  el.dataset.kind = "mermaid";
  el.dataset.hash = hash;
  el.innerHTML = `<div class="diagram-body"><pre class="diagram-pending"><code></code></pre></div>`;
  el.querySelector("code").textContent = src;
  return el;
}

describe("Mermaid solid node borders", () => {
  it.each(["light", "dark"])("the %s config switches off the border gradient and the drop shadow", (theme) => {
    const { themeVariables } = mermaidConfig(theme);
    expect(themeVariables.useGradient).toBe(false);
    expect(themeVariables.dropShadow).toBe("none");
    expect(mermaidConfig(theme).theme).toBe(theme === "dark" ? "dark" : "default");
  });

  it("the config reaches mermaid.initialize", async () => {
    const mermaid = (await import("mermaid")).default;
    setTheme("dark", {});
    const root = document.createElement("div");
    const el = placeholder("cfg-1", "flowchart LR\n A --> B");
    root.append(el);
    document.body.append(root);
    await hydrateDiagrams(root);
    await whenIdle();
    expect(mermaid.config.themeVariables).toEqual({ useGradient: false, dropShadow: "none" });
    root.remove();
    setTheme("light", {});
  });
});

describe("Mermaid text contrast in the pipeline", () => {
  it("a node with a custom fill gets a readable label colour from the theme variables", async () => {
    document.documentElement.style.setProperty("--n62-background", "#fafafa");
    setTheme("light", {});
    const root = document.createElement("div");
    const el = placeholder("fill-1", "FILLED");
    root.append(el);
    document.body.append(root);
    await hydrateDiagrams(root);
    await whenIdle();
    expect(el.querySelector("span").style.color).toBe("rgb(250, 250, 250)");
    document.documentElement.style.removeProperty("--n62-background");
    root.remove();
  });
});

describe("diagram hydration", () => {
  beforeEach(() => {
    calls.length = 0;
    document.body.innerHTML = "";
    setTheme("light", {});
  });

  it("re-renders after a theme change with the original source (the placeholder text is gone after the first render)", async () => {
    const root = document.createElement("div");
    const el = placeholder("h1-2", "flowchart LR\n A --> B");
    root.append(el);
    document.body.append(root);

    await hydrateDiagrams(root);
    expect(el.querySelector("svg").dataset.theme).toBe("default");
    expect(el.querySelector(".diagram-pending")).toBeNull(); // placeholder replaced

    setTheme("dark", {});
    await hydrateDiagrams(root);
    await whenIdle();
    expect(calls.at(-1).src).toBe("flowchart LR\n A --> B");
    expect(el.querySelector("svg").dataset.theme).toBe("dark");
    expect(el.querySelector(".diagram-error")).toBeNull();
  });

  it("a theme switch while jobs are queued never leaves a diagram in the wrong theme", async () => {
    const root = document.createElement("div");
    const a = placeholder("a1-2", "graph A");
    const b = placeholder("b1-2", "graph B");
    root.append(a, b);
    document.body.append(root);

    const first = hydrateDiagrams(root); // both queued as light
    setTheme("dark", {});
    const second = hydrateDiagrams(root); // both queued as dark
    await Promise.all([first, second]);
    await whenIdle();

    for (const el of [a, b]) {
      expect(el.dataset.theme).toBe("dark");
      expect(el.querySelector("svg").dataset.theme).toBe("dark");
    }
    // switching back uses the cache of the light renders, which must be real light renders
    setTheme("light", {});
    await hydrateDiagrams(root);
    await whenIdle();
    for (const el of [a, b]) expect(el.querySelector("svg").dataset.theme).toBe("default");
  });
});
