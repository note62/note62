// @vitest-environment jsdom
import fs from "node:fs";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { canonical } from "../src/canon.js";
import { close, uniqueIds, initDiagramZoom, isOpen, isShrunk, lengthPx, naturalSize, open, refresh } from "../src/diagram-zoom.js";

const LABELS = { diagramZoom: "Zoom", diagramZoomClose: "Close it" };

/** A diagram whose SVG is laid out `rendered` px wide (jsdom has no layout, so the measurement is stubbed). */
function diagram(svgAttrs, rendered, extra = "") {
  const el = document.createElement("div");
  el.className = "diagram";
  el.innerHTML = `<div class="diagram-body"><svg ${svgAttrs}>${extra}</svg></div>`;
  el.querySelector("svg").getBoundingClientRect = () => ({ width: rendered });
  document.body.appendChild(el);
  return el;
}

beforeEach(() => {
  document.body.innerHTML = "";
});
afterEach(() => close());

describe("natural size", () => {
  it("reads lengths in CSS units", () => {
    expect(lengthPx("300")).toBe(300);
    expect(lengthPx("300px")).toBe(300);
    expect(lengthPx("75pt")).toBe(100);
    expect(lengthPx("100%")).toBeNull();
    expect(lengthPx("")).toBeNull();
    expect(lengthPx(null)).toBeNull();
  });

  it("takes the natural width from the width attribute, the max-width of Mermaid or the viewBox", () => {
    const svg = (attrs) => diagram(attrs, 0).querySelector("svg");
    expect(naturalSize(svg('width="600" height="300"'))).toEqual({ width: 600, height: 300 });
    expect(naturalSize(svg('width="100%" style="max-width: 1200px" viewBox="0 0 1200 400"'))).toEqual({ width: 1200, height: 400 });
    expect(naturalSize(svg('width="100%" viewBox="0 0 500 250"'))).toEqual({ width: 500, height: 250 });
    expect(naturalSize(svg('width="75pt" height="30pt" viewBox="0 0 75 30"'))).toEqual({ width: 100, height: 40 });
    expect(naturalSize(svg('width="100%"'))).toBeNull();
  });

  it("decides shrunk with a tolerance for sub-pixel layout", () => {
    expect(isShrunk(1000, 600)).toBe(true);
    expect(isShrunk(600, 599.2)).toBe(false);
    expect(isShrunk(600, 600)).toBe(false);
    expect(isShrunk(600, 0)).toBe(false); // folded away: no box
  });
});

describe("zoomable marking", () => {
  it("marks only a diagram that is shown smaller than it is", () => {
    const small = diagram('width="1000" height="500"', 600);
    const fits = diagram('width="400" height="200"', 400);
    refresh(document.body, LABELS);
    expect(small.classList.contains("zoomable")).toBe(true);
    expect(small.tabIndex).toBe(0);
    expect(small.getAttribute("role")).toBe("button");
    expect(small.getAttribute("aria-label")).toBe("Zoom");
    expect(fits.classList.contains("zoomable")).toBe(false);
    expect(fits.hasAttribute("tabindex")).toBe(false);
    expect(fits.hasAttribute("role")).toBe(false);
  });

  it("drops the mark when the window grows and the diagram fits", () => {
    const el = diagram('width="1000" height="500"', 600);
    refresh(document.body, LABELS);
    el.querySelector("svg").getBoundingClientRect = () => ({ width: 1000 });
    refresh(document.body, LABELS);
    expect(el.classList.contains("zoomable")).toBe(false);
    expect(el.hasAttribute("aria-label")).toBe(false);
  });

  it("ignores error blocks and diagrams without a known size", () => {
    const failed = diagram('width="1000"', 100);
    failed.classList.add("has-error");
    const unknown = diagram('width="100%"', 100);
    refresh(document.body, LABELS);
    expect(failed.classList.contains("zoomable")).toBe(false);
    expect(unknown.classList.contains("zoomable")).toBe(false);
  });
});

describe("full-size view", () => {
  it("opens the diagram at its natural size and closes with Escape, the button and a click outside", () => {
    const el = diagram('width="100%" style="max-width: 900px" viewBox="0 0 900 300"', 450, '<g id="x"></g>');
    expect(open(el, LABELS)).toBe(true);
    expect(isOpen()).toBe(true);
    const dialog = document.querySelector(".diagram-zoom");
    expect(dialog.getAttribute("role")).toBe("dialog");
    const svg = dialog.querySelector("svg");
    expect(svg.style.width).toBe("900px");
    expect(svg.style.height).toBe("300px");
    expect(svg.querySelector("#x")).not.toBeNull();
    expect(el.querySelector("svg").style.maxWidth).toBe("900px"); // the original is untouched
    expect(dialog.querySelector("button").getAttribute("aria-label")).toBe("Close it");

    dialog.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
    expect(isOpen()).toBe(false);
    expect(document.querySelector(".diagram-zoom")).toBeNull();

    open(el, LABELS);
    document.querySelector(".diagram-zoom-close").click();
    expect(isOpen()).toBe(false);

    open(el, LABELS);
    document.querySelector(".diagram-zoom-panel").click(); // inside: stays open
    expect(isOpen()).toBe(true);
    document.querySelector(".diagram-zoom").click(); // the backdrop
    expect(isOpen()).toBe(false);
  });

  it("does not open a diagram that is not shrunk", () => {
    const el = diagram('width="400" height="200"', 400);
    expect(open(el, LABELS)).toBe(false);
    expect(isOpen()).toBe(false);
  });
});

describe("wiring", () => {
  function setup() {
    const content = document.createElement("div");
    document.body.appendChild(content);
    const el = document.createElement("div");
    el.className = "diagram";
    el.innerHTML = `<div class="diagram-body"><svg width="1000" height="500"><a href="#t"><text>link</text></a><rect/></svg></div>`;
    el.querySelector("svg").getBoundingClientRect = () => ({ width: 500 });
    content.appendChild(el);
    initDiagramZoom(content, () => LABELS);
    refresh(content, LABELS);
    return { content, el };
  }

  it("opens on a click and on Enter or Space, not on a click in a link", () => {
    const { el } = setup();
    el.querySelector("a").dispatchEvent(new MouseEvent("click", { bubbles: true }));
    expect(isOpen()).toBe(false);
    el.querySelector("rect").dispatchEvent(new MouseEvent("click", { bubbles: true }));
    expect(isOpen()).toBe(true);
    close();
    el.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
    expect(isOpen()).toBe(true);
    close();
    el.dispatchEvent(new KeyboardEvent("keydown", { key: " ", bubbles: true }));
    expect(isOpen()).toBe(true);
  });

  it("does not react on a diagram that is not shrunk", () => {
    const { content, el } = setup();
    el.querySelector("svg").getBoundingClientRect = () => ({ width: 1000 });
    refresh(content, LABELS);
    el.querySelector("rect").dispatchEvent(new MouseEvent("click", { bubbles: true }));
    el.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true }));
    expect(isOpen()).toBe(false);
  });
});

describe("clone ids", () => {
  it("renames the root id and every reference to it, leaving other diagrams' ids alone", () => {
    const el = diagram(
      'id="mmd-1" width="100%" style="max-width: 900px" viewBox="0 0 900 300"',
      450,
      '<style>#mmd-1 .node{fill:red}#mmd-12 .x{fill:blue}</style><marker id="mmd-1_end"></marker><path marker-end="url(#mmd-1_end)"/>',
    );
    const clone = el.querySelector("svg").cloneNode(true);
    uniqueIds(clone);
    expect(clone.id).toBe("mmd-1-full");
    expect(clone.querySelector("marker").id).toBe("mmd-1-full_end");
    expect(clone.querySelector("path").getAttribute("marker-end")).toBe("url(#mmd-1-full_end)");
    expect(clone.querySelector("style").textContent).toBe("#mmd-1-full .node{fill:red}#mmd-12 .x{fill:blue}");
    expect(el.querySelector("svg").id).toBe("mmd-1"); // the original is untouched
  });

  it("opens with a scoped clone", () => {
    const el = diagram('id="mmd-7" width="100%" style="max-width: 900px" viewBox="0 0 900 300"', 450, "<style>#mmd-7 g{fill:red}</style>");
    open(el, LABELS);
    const svg = document.querySelector(".diagram-zoom svg");
    expect(svg.id).toBe("mmd-7-full");
    expect(svg.querySelector("style").textContent).toContain("#mmd-7-full g");
  });
});

describe("stale view and canonical form", () => {
  it("closes when the diagram it was opened from leaves the document", async () => {
    const content = document.createElement("div");
    document.body.appendChild(content);
    const el = document.createElement("div");
    el.className = "diagram";
    el.innerHTML = '<div class="diagram-body"><svg width="1000" height="500"></svg></div>';
    el.querySelector("svg").getBoundingClientRect = () => ({ width: 500 });
    content.appendChild(el);
    initDiagramZoom(content, () => LABELS);
    open(el, LABELS);
    expect(isOpen()).toBe(true);
    el.remove();
    await new Promise((r) => setTimeout(r, 0)); // mutation observers run as microtasks
    expect(isOpen()).toBe(false);
  });

  it("leaves the zoom decoration out of the canonical form", () => {
    const plain = document.createElement("div");
    plain.className = "diagram";
    plain.dataset.hash = "a-1";
    const marked = plain.cloneNode(true);
    marked.className = "diagram zoomable";
    marked.tabIndex = 0;
    marked.setAttribute("role", "button");
    marked.setAttribute("aria-label", "Zoom");
    expect(canonical(marked)).toBe(canonical(plain));
  });
});

describe("keyboard and redraw", () => {
  const tab = (shiftKey = false) => document.querySelector(".diagram-zoom").dispatchEvent(new KeyboardEvent("keydown", { key: "Tab", shiftKey, bubbles: true, cancelable: true }));

  it("cycles focus through the panel, the links of the diagram and the button, wrapping at the ends", () => {
    const el = diagram('width="1000" height="500"', 500, '<a href="#a"><text>a</text></a><a href="#b"><text>b</text></a><a><text>no href</text></a>');
    open(el, LABELS);
    const panel = document.querySelector(".diagram-zoom-panel");
    const [a, b] = document.querySelectorAll(".diagram-zoom a[href]");
    const button = document.querySelector(".diagram-zoom-close");
    expect(document.activeElement).toBe(panel);
    tab(true); // before the first: wraps to the last
    expect(document.activeElement).toBe(button);
    tab(); // after the last: wraps to the first
    expect(document.activeElement).toBe(panel);
    a.focus(); // in between the browser moves focus: no interference
    const event = new KeyboardEvent("keydown", { key: "Tab", bubbles: true, cancelable: true });
    a.dispatchEvent(event);
    expect(event.defaultPrevented).toBe(false);
    b.focus();
    expect(document.activeElement).toBe(b);
  });

  function inContent(attrs) {
    const content = document.createElement("div");
    document.body.appendChild(content);
    const el = document.createElement("div");
    el.className = "diagram";
    content.appendChild(el);
    const draw = (color, width) => {
      el.innerHTML = `<div class="diagram-body"><svg ${attrs}><rect fill="${color}"/></svg></div>`;
      el.querySelector("svg").getBoundingClientRect = () => ({ width });
    };
    draw("black", 500);
    initDiagramZoom(content, () => LABELS);
    return { el, draw };
  }

  it("redraws the clone when the page draws the diagram again (theme change)", async () => {
    const { el, draw } = inContent('width="1000" height="500"');
    open(el, LABELS);
    expect(document.querySelector(".diagram-zoom rect").getAttribute("fill")).toBe("black");
    draw("white", 500);
    await new Promise((r) => setTimeout(r, 0));
    expect(isOpen()).toBe(true);
    expect(document.querySelectorAll(".diagram-zoom svg")).toHaveLength(1);
    expect(document.querySelector(".diagram-zoom rect").getAttribute("fill")).toBe("white");
  });

  it("closes when the redrawn diagram is no longer shrunk", async () => {
    const { el, draw } = inContent('width="1000" height="500"');
    open(el, LABELS);
    draw("white", 1000);
    await new Promise((r) => setTimeout(r, 0));
    expect(isOpen()).toBe(false);
  });
});

describe("other diagram kinds", () => {
  it("handles the SVG shapes of Graphviz (pt units, no root id) and Markmap (px size, viewBox with an offset)", () => {
    const dot = diagram('width="600pt" height="300pt" viewBox="0.00 0.00 600.00 300.00"', 400, '<g class="graph"></g>');
    const map = diagram('class="markmap" width="900" height="400" viewBox="-20 -10 900 400"', 450, "<g></g>");
    refresh(document.body, LABELS);
    expect(dot.classList.contains("zoomable")).toBe(true);
    expect(map.classList.contains("zoomable")).toBe(true);
    expect(open(dot, LABELS)).toBe(true);
    const svg = document.querySelector(".diagram-zoom svg");
    expect(svg.style.width).toBe("800px"); // 600pt
    expect(svg.style.height).toBe("400px");
    close();
    expect(open(map, LABELS)).toBe(true);
    expect(document.querySelector(".diagram-zoom svg").style.width).toBe("900px");
  });
});

describe("interactions inside the view", () => {
  const withLinks = () =>
    diagram('width="1000" height="500"', 500, '<a href="#details"><text>anchor</text></a><a class="wikilink" href="x"><text>wiki</text></a><a data-external="1" href="https://example.com"><text>ext</text></a>');
  const click = (el) => el.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }));

  it("closes when a link of the note is followed, and stays for an external link", () => {
    const el = withLinks();
    for (const selector of ['a[href="#details"]', "a.wikilink"]) {
      open(el, LABELS);
      click(document.querySelector(`.diagram-zoom ${selector}`));
      expect(isOpen()).toBe(false);
    }
    open(el, LABELS);
    click(document.querySelector(".diagram-zoom a[data-external]"));
    expect(isOpen()).toBe(true);
  });

  it("lets the page handle the click after the view closed (the link stays in the event path)", () => {
    const el = withLinks();
    open(el, LABELS);
    const seen = [];
    const handler = (event) => seen.push(event.target.closest("a")?.getAttribute("href"));
    document.addEventListener("click", handler);
    click(document.querySelector('.diagram-zoom a[href="#details"]'));
    document.removeEventListener("click", handler);
    expect(seen).toEqual(["#details"]);
  });

  it("closes on Escape even when the focus is outside the dialog", () => {
    open(withLinks(), LABELS);
    document.body.focus();
    document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true }));
    expect(isOpen()).toBe(false);
  });
});

describe("styles of the full-size view", () => {
  it("rules that style a diagram SVG by its .diagram ancestor (Markmap theme variables) also match inside the view", () => {
    const css = fs.readFileSync("src/preview.css", "utf8");
    const themed = css.split("}").filter((rule) => rule.includes("--markmap-") && rule.includes("{"));
    expect(themed.length).toBeGreaterThan(0);
    for (const rule of themed) {
      const selector = rule.split("{")[0];
      expect(selector, rule).toContain(".diagram svg.markmap");
      expect(selector, rule).toContain(".diagram-zoom svg.markmap");
    }
  });
});
