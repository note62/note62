// Readable text on diagram shapes with a custom background (PlantUML `participant "A" #navy`).
// The engine colours all text with one theme colour (black in light, white in dark), regardless of the
// fill an author gave a shape. After rendering, every text that still has that theme colour is matched to
// the smallest filled shape it lies in; when the contrast against that fill is too low, the text becomes
// black or white, whichever reads better. Explicit author colours (`<color:red>`) and text outside any
// shape (arrow labels, actor names) keep what the engine produced.

const MIN_CONTRAST = 4.5;
const THEME_TEXT = { light: "#000000", dark: "#FFFFFF" };
const SHAPES = "rect, circle, ellipse, polygon, path";

/** Parses #rgb, #rrggbb, #rrggbbaa and rgb()/rgba(); null for anything else (url(#gradient), none, names). */
export function parseColor(value) {
  if (!value) return null;
  const v = value.trim().toLowerCase();
  let m = /^#([0-9a-f]{3,4})$/.exec(v);
  if (m) {
    const h = m[1];
    return { r: parseInt(h[0] + h[0], 16), g: parseInt(h[1] + h[1], 16), b: parseInt(h[2] + h[2], 16), a: h[3] ? parseInt(h[3] + h[3], 16) / 255 : 1 };
  }
  m = /^#([0-9a-f]{6})([0-9a-f]{2})?$/.exec(v);
  if (m) {
    const n = parseInt(m[1], 16);
    return { r: n >> 16, g: (n >> 8) & 255, b: n & 255, a: m[2] ? parseInt(m[2], 16) / 255 : 1 };
  }
  m = /^rgba?\(\s*(\d+)\s*[, ]\s*(\d+)\s*[, ]\s*(\d+)\s*(?:[,/]\s*([\d.]+%?)\s*)?\)$/.exec(v);
  if (m) {
    let a = 1;
    if (m[4] !== undefined) a = m[4].endsWith("%") ? parseFloat(m[4]) / 100 : parseFloat(m[4]);
    return { r: +m[1], g: +m[2], b: +m[3], a };
  }
  return null;
}

/** WCAG relative luminance of an sRGB colour. */
export function luminance({ r, g, b }) {
  const lin = (c) => {
    const s = c / 255;
    return s <= 0.03928 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
  };
  return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
}

/** WCAG contrast ratio (1..21) of two colours. */
export function contrast(a, b) {
  const la = luminance(a);
  const lb = luminance(b);
  return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
}

/** Black or white, whichever has the higher contrast against `fill`. */
export function readableOn(fill) {
  return contrast(fill, { r: 0, g: 0, b: 0 }) >= contrast(fill, { r: 255, g: 255, b: 255 }) ? "#000000" : "#FFFFFF";
}

function numbers(s) {
  return (s.match(/-?\d*\.?\d+(?:e[-+]?\d+)?/gi) || []).map(Number);
}

/** Bounding box [x1, y1, x2, y2] of a shape element, or null when it cannot be told safely. */
function boxOf(el) {
  const num = (name) => parseFloat(el.getAttribute(name) || "0");
  switch (el.localName) {
    case "rect":
      return [num("x"), num("y"), num("x") + num("width"), num("y") + num("height")];
    case "circle":
      return [num("cx") - num("r"), num("cy") - num("r"), num("cx") + num("r"), num("cy") + num("r")];
    case "ellipse":
      return [num("cx") - num("rx"), num("cy") - num("ry"), num("cx") + num("rx"), num("cy") + num("ry")];
    case "polygon":
    case "path": {
      const d = el.localName === "path" ? el.getAttribute("d") || "" : el.getAttribute("points") || "";
      // arcs and relative commands carry numbers that are not coordinates
      if (/[a-zA-Z]/.test(d.replace(/[MLCQHVSTZ]/g, "")) || /[HV]/.test(d)) return null;
      const n = numbers(d);
      if (n.length < 4 || n.length % 2) return null;
      let [x1, y1, x2, y2] = [Infinity, Infinity, -Infinity, -Infinity];
      const poly = [];
      for (let i = 0; i < n.length; i += 2) {
        poly.push([n[i], n[i + 1]]);
        x1 = Math.min(x1, n[i]);
        x2 = Math.max(x2, n[i]);
        y1 = Math.min(y1, n[i + 1]);
        y2 = Math.max(y2, n[i + 1]);
      }
      const box = [x1, y1, x2, y2];
      box.poly = poly; // lets the caller test real containment, not just the bounding box
      return box;
    }
  }
  return null;
}

/** Whether the point lies inside the shape itself (polygon test for polygons and paths, else the box). */
function contains(shape, x, y) {
  const [x1, y1, x2, y2] = shape.box;
  if (x < x1 || x > x2 || y < y1 || y > y2) return false;
  const poly = shape.box.poly;
  if (!poly) return true;
  let inside = false;
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const [xi, yi] = poly[i];
    const [xj, yj] = poly[j];
    if (yi > y !== yj > y && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}

let measureContext;

/** Width of the text from real font metrics (canvas, like the engine does), or null when unavailable. */
function measuredWidth(text, size) {
  try {
    measureContext ??= document.createElement("canvas").getContext("2d") || false;
    if (!measureContext) return null;
    const style = text.getAttribute("font-style") === "italic" ? "italic " : "";
    const weight = text.getAttribute("font-weight") === "bold" ? "bold " : "";
    measureContext.font = `${style}${weight}${size}px ${text.getAttribute("font-family") || "sans-serif"}`;
    const w = measureContext.measureText(text.textContent || "").width;
    return w > 0 ? w : null;
  } catch {
    return null;
  }
}

/** Points along the text that must all lie in a shape for the text to count as drawn on it. */
function probes(text, x, y) {
  const size = parseFloat(text.getAttribute("font-size")) || 14;
  const chars = (text.textContent || "").length;
  // without real metrics a deliberately low estimate (about the narrowest common glyph, "i" is 0.22 em): a shape is sized to
  // fit the real text, so a too short text still ends inside it, while a too long one could miss it
  const width = parseFloat(text.getAttribute("textLength")) || measuredWidth(text, size) || chars * size * 0.2;
  const anchor = text.getAttribute("text-anchor") || "start";
  const left = anchor === "middle" ? x - width / 2 : anchor === "end" ? x - width : x;
  // the ends are inset, so a label that merely starts at the edge of a shape (a branch label next to a
  // decision diamond) is not taken for text inside it
  return [left + 1, left + width / 2, left + width - 1].map((px) => [px, y]);
}

function transformed(el, svg) {
  for (let n = el; n && n !== svg; n = n.parentElement) if (n.hasAttribute("transform")) return true;
  return false;
}

/**
 * Fixes text colours in a PlantUML SVG element in place. `theme` is the app theme the diagram was
 * rendered for ("light" | "dark"), which decides the engine's default text colour.
 */
export function fixTextContrast(svg, theme) {
  const themeText = parseColor(THEME_TEXT[theme] || THEME_TEXT.light);
  const shapes = [];
  for (const el of svg.querySelectorAll(SHAPES)) {
    const fill = parseColor(el.getAttribute("fill"));
    if (!fill || fill.a === 0 || transformed(el, svg)) continue; // invisible, gradient or moved
    const box = boxOf(el);
    if (!box) continue;
    // a translucent fill has no known colour without compositing: text on it is left alone
    shapes.push({ fill, opaque: fill.a === 1, box, area: (box[2] - box[0]) * (box[3] - box[1]) });
  }
  if (!shapes.length) return;
  for (const text of svg.querySelectorAll("text")) {
    const color = parseColor(text.getAttribute("fill"));
    // only the engine's theme colour is replaced: an author's explicit colour stays
    if (!color || color.r !== themeText.r || color.g !== themeText.g || color.b !== themeText.b || transformed(text, svg)) continue;
    const x = parseFloat(text.getAttribute("x"));
    const y = parseFloat(text.getAttribute("y")) - 0.3 * (parseFloat(text.getAttribute("font-size")) || 14);
    if (Number.isNaN(x) || Number.isNaN(y)) continue;
    const points = probes(text, x, y);
    let best = null;
    for (const s of shapes) {
      if (!points.every(([px, py]) => contains(s, px, py))) continue;
      if (!best || s.area <= best.area) best = s; // smallest wins, the later one on a tie (drawn on top)
    }
    if (best && best.opaque && contrast(themeText, best.fill) < MIN_CONTRAST) text.setAttribute("fill", readableOn(best.fill));
  }
}

/** Applies fixTextContrast to an SVG string (the engine output after sanitising). */
export function fixSvgTextContrast(svgText, theme) {
  const holder = document.createElement("template");
  holder.innerHTML = svgText;
  const svg = holder.content.querySelector("svg");
  if (!svg) return svgText;
  fixTextContrast(svg, theme);
  return holder.innerHTML;
}
