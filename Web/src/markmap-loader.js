// Lazy chunk: Markmap (outline -> mind map). markmap-view draws into an SVG that must be attached and
// laid out to measure its text, so the map is built in a hidden scratch element and only its markup is
// kept: a static SVG (all nodes expanded, no zoom or pan, no toolbar).
import { Markmap } from "markmap-view";
import { outlineToTree } from "./markmap-outline.js";

const SVG_NS = "http://www.w3.org/2000/svg";
const MAX_WIDTH = 320;
const RENDER_TIMEOUT_MS = 10000;
let nextId = 0;

function timeout(ms) {
  return new Promise((_, reject) => setTimeout(() => reject(new Error("Mind map rendering timed out.")), ms));
}

/** Renders an outline to a static SVG string. Throws when the source has no nodes. */
export async function renderMarkmap(src, { notePath = "" } = {}) {
  const tree = outlineToTree(src, notePath);
  if (!tree.content && tree.children.length === 0) throw Object.assign(new Error("Empty mind map"), { code: "empty" });
  const holder = document.createElement("div");
  holder.setAttribute("aria-hidden", "true");
  holder.style.cssText = "position:absolute;left:-10000px;top:0;width:1200px;height:800px;visibility:hidden";
  const svg = document.createElementNS(SVG_NS, "svg");
  svg.setAttribute("class", "markmap");
  svg.style.cssText = "width:1200px;height:800px";
  holder.append(svg);
  document.body.append(holder);
  try {
    const mm = new Markmap(svg, {
      id: "mm" + nextId++,
      autoFit: false,
      duration: 0,
      zoom: false,
      pan: false,
      scrollForPan: false,
      initialExpandLevel: -1,
      maxWidth: MAX_WIDTH,
    });
    // markmap animates with d3 transitions and waits for a frame (requestAnimationFrame), neither of which
    // runs while the page is hidden (editor-only mode): the queue of diagrams would stall. Transitions
    // are replaced by direct updates and the single frame wait by a timer; the real function is restored
    // before the first await, so other code never sees the substitute.
    mm.transition = (selection) => selection;
    const realFrame = window.requestAnimationFrame;
    window.requestAnimationFrame = (callback) => setTimeout(() => callback(performance.now()), 0);
    let done;
    try {
      done = mm.setData(tree);
    } finally {
      window.requestAnimationFrame = realFrame;
    }
    await Promise.race([done, timeout(RENDER_TIMEOUT_MS)]);
    const { x1, x2, y1, y2 } = mm.state.rect;
    const pad = 8;
    const w = Math.max(1, Math.ceil(x2 - x1 + 2 * pad));
    const h = Math.max(1, Math.ceil(y2 - y1 + 2 * pad));
    // the library fits the map to its viewport with a transform; a fixed viewBox replaces that
    svg.querySelector(":scope > g")?.removeAttribute("transform");
    // only the temporary viewport size goes: markmap keeps --markmap-max-width (label wrapping) in the style
    svg.style.removeProperty("width");
    svg.style.removeProperty("height");
    svg.setAttribute("viewBox", `${Math.floor(x1 - pad)} ${Math.floor(y1 - pad)} ${w} ${h}`);
    svg.setAttribute("width", String(w));
    svg.setAttribute("height", String(h));
    svg.setAttribute("xmlns", SVG_NS);
    const markup = svg.outerHTML;
    mm.destroy(); // clears the SVG, so only after the markup is taken
    return markup;
  } finally {
    holder.remove();
  }
}
