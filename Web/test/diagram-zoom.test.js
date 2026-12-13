// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { close, initDiagramZoom, isOpen, isShrunk, lengthPx, naturalSize, open, refresh } from "../src/diagram-zoom.js";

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
