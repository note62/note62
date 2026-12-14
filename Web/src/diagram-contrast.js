// Readable text on diagram shapes with a custom background (PlantUML `participant "A" #navy`, Graphviz
// `fillcolor=navy`, Mermaid `style A fill:#000080`). The engines colour all text with one theme colour,
// regardless of the fill an author gave a shape. After rendering, every text that still has that colour is
// matched to the smallest filled shape it lies in (PlantUML, Graphviz) or to the node it belongs to
// (Mermaid); when the contrast against that fill is too low, the text gets the preview theme's text or
// background colour, whichever reads better (black or white when neither reaches the ratio). Explicit author
// colours (`<color:red>`, `fontcolor=red`) and text outside any shape (arrow labels) are left alone.

const MIN_CONTRAST = 4.5;
const THEME_TEXT = { light: "#000000", dark: "#FFFFFF" };
const SHAPES = "rect, circle, ellipse, polygon, path";

// SVG / CSS colour keywords (Graphviz writes fills by name: fill="navy")
const NAMED = Object.fromEntries(
  "aliceblue:f0f8ff,antiquewhite:faebd7,aqua:00ffff,aquamarine:7fffd4,azure:f0ffff,beige:f5f5dc,bisque:ffe4c4,black:000000,blanchedalmond:ffebcd,blue:0000ff,blueviolet:8a2be2,brown:a52a2a,burlywood:deb887,cadetblue:5f9ea0,chartreuse:7fff00,chocolate:d2691e,coral:ff7f50,cornflowerblue:6495ed,cornsilk:fff8dc,crimson:dc143c,cyan:00ffff,darkblue:00008b,darkcyan:008b8b,darkgoldenrod:b8860b,darkgray:a9a9a9,darkgreen:006400,darkgrey:a9a9a9,darkkhaki:bdb76b,darkmagenta:8b008b,darkolivegreen:556b2f,darkorange:ff8c00,darkorchid:9932cc,darkred:8b0000,darksalmon:e9967a,darkseagreen:8fbc8f,darkslateblue:483d8b,darkslategray:2f4f4f,darkslategrey:2f4f4f,darkturquoise:00ced1,darkviolet:9400d3,deeppink:ff1493,deepskyblue:00bfff,dimgray:696969,dimgrey:696969,dodgerblue:1e90ff,firebrick:b22222,floralwhite:fffaf0,forestgreen:228b22,fuchsia:ff00ff,gainsboro:dcdcdc,ghostwhite:f8f8ff,gold:ffd700,goldenrod:daa520,gray:808080,grey:808080,green:008000,greenyellow:adff2f,honeydew:f0fff0,hotpink:ff69b4,indianred:cd5c5c,indigo:4b0082,ivory:fffff0,khaki:f0e68c,lavender:e6e6fa,lavenderblush:fff0f5,lawngreen:7cfc00,lemonchiffon:fffacd,lightblue:add8e6,lightcoral:f08080,lightcyan:e0ffff,lightgoldenrodyellow:fafad2,lightgray:d3d3d3,lightgreen:90ee90,lightgrey:d3d3d3,lightpink:ffb6c1,lightsalmon:ffa07a,lightseagreen:20b2aa,lightskyblue:87cefa,lightslategray:778899,lightslategrey:778899,lightsteelblue:b0c4de,lightyellow:ffffe0,lime:00ff00,limegreen:32cd32,linen:faf0e6,magenta:ff00ff,maroon:800000,mediumaquamarine:66cdaa,mediumblue:0000cd,mediumorchid:ba55d3,mediumpurple:9370db,mediumseagreen:3cb371,mediumslateblue:7b68ee,mediumspringgreen:00fa9a,mediumturquoise:48d1cc,mediumvioletred:c71585,midnightblue:191970,mintcream:f5fffa,mistyrose:ffe4e1,moccasin:ffe4b5,navajowhite:ffdead,navy:000080,oldlace:fdf5e6,olive:808000,olivedrab:6b8e23,orange:ffa500,orangered:ff4500,orchid:da70d6,palegoldenrod:eee8aa,palegreen:98fb98,paleturquoise:afeeee,palevioletred:db7093,papayawhip:ffefd5,peachpuff:ffdab9,peru:cd853f,pink:ffc0cb,plum:dda0dd,powderblue:b0e0e6,purple:800080,rebeccapurple:663399,red:ff0000,rosybrown:bc8f8f,royalblue:4169e1,saddlebrown:8b4513,salmon:fa8072,sandybrown:f4a460,seagreen:2e8b57,seashell:fff5ee,sienna:a0522d,silver:c0c0c0,skyblue:87ceeb,slateblue:6a5acd,slategray:708090,slategrey:708090,snow:fffafa,springgreen:00ff7f,steelblue:4682b4,tan:d2b48c,teal:008080,thistle:d8bfd8,tomato:ff6347,turquoise:40e0d0,violet:ee82ee,wheat:f5deb3,white:ffffff,whitesmoke:f5f5f5,yellow:ffff00,yellowgreen:9acd32"
    .split(",")
    .map((e) => e.split(":")),
);

/** Parses #rgb, #rrggbb, #rrggbbaa, rgb()/rgba() and colour names; null for anything else (url(#gradient), none). */
export function parseColor(value) {
  if (!value) return null;
  let v = value.trim().toLowerCase();
  if (v === "transparent") return { r: 0, g: 0, b: 0, a: 0 };
  if (Object.hasOwn(NAMED, v)) v = "#" + NAMED[v];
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

/**
 * A text colour for `fill`: the preview theme's text or background colour (`palette` = { text, background },
 * CSS colours) when one of them reaches the minimum ratio, otherwise black or white, whichever reads better.
 */
export function readableOn(fill, palette = {}) {
  let best = null;
  for (const css of [palette.text, palette.background]) {
    const rgb = parseColor(css);
    if (!rgb || rgb.a !== 1) continue;
    const c = contrast(fill, rgb);
    if (c >= MIN_CONTRAST && (!best || c > best.c)) best = { c, css: css.trim() };
  }
  if (best) return best.css;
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
    case "circle": {
      const box = [num("cx") - num("r"), num("cy") - num("r"), num("cx") + num("r"), num("cy") + num("r")];
      box.round = [num("cx"), num("cy"), num("r"), num("r")];
      return box;
    }
    case "ellipse": {
      const box = [num("cx") - num("rx"), num("cy") - num("ry"), num("cx") + num("rx"), num("cy") + num("ry")];
      box.round = [num("cx"), num("cy"), num("rx"), num("ry")];
      return box;
    }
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

/** Whether the point lies inside the shape itself (polygon test for polygons and paths, equation for circles, else the box). */
function contains(shape, x, y) {
  const [x1, y1, x2, y2] = shape.box;
  if (x < x1 || x > x2 || y < y1 || y > y2) return false;
  const round = shape.box.round;
  if (round && round[2] > 0 && round[3] > 0) return ((x - round[0]) / round[2]) ** 2 + ((y - round[1]) / round[3]) ** 2 <= 1;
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

// A transform between the element and `root` moves it relative to the other shapes. Elements that share the
// transform of `root` itself (Graphviz puts everything below one `g.graph` with a translate) stay comparable.
function transformed(el, root) {
  for (let n = el; n && n !== root; n = n.parentElement) if (n.hasAttribute("transform")) return true;
  return false;
}

/** The opacity (0..1) an SVG property gives an element, from its attribute or inline style; 1 when unset or unparsable. */
function opacityOf(el, name) {
  const inline = new RegExp(`(?:^|;)\\s*${name}\\s*:\\s*([^;]+)`).exec(el.getAttribute("style") || "");
  const raw = (inline ? inline[1] : el.getAttribute(name) || "1").trim();
  const v = raw.endsWith("%") ? parseFloat(raw) / 100 : parseFloat(raw);
  return Number.isNaN(v) ? 1 : Math.min(1, Math.max(0, v));
}

/** The fill of a shape with its own alpha, `fill-opacity` and the `opacity` of the shape and its ancestors multiplied in. */
function effectiveFill(el) {
  const fill = parseColor(rawFill(el));
  if (!fill) return null;
  let a = fill.a * opacityOf(el, "fill-opacity");
  for (let n = el; n && n.nodeType === 1; n = n.parentElement) a *= opacityOf(n, "opacity");
  return { ...fill, a };
}

/** The fill of a shape as written: the inline style wins over the attribute; "" when the shape has none. */
function rawFill(el) {
  const inline = /(?:^|;)\s*fill\s*:\s*([^;]+)/.exec(el.getAttribute("style") || "");
  return (inline ? inline[1] : el.getAttribute("fill") || "").trim();
}

/**
 * Fixes text colours in a PlantUML or Graphviz SVG element in place. `theme` is the app theme the diagram
 * was rendered for ("light" | "dark"), which decides the engine's default text colour (PlantUML); options:
 * `themeText` the default text colour the engine was given (Graphviz), `palette` the colours to pick from
 * (see readableOn), `root` a selector of the group whose transform all shapes share (Graphviz: "g.graph").
 */
export function fixTextContrast(svg, theme, { themeText: given, palette, root: rootSelector } = {}) {
  const themeText = parseColor(given) || parseColor(THEME_TEXT[theme] || THEME_TEXT.light);
  const root = (rootSelector && svg.querySelector(rootSelector)) || svg;
  const shapes = [];
  for (const el of svg.querySelectorAll(SHAPES)) {
    const raw = rawFill(el).toLowerCase();
    if (!raw || raw === "none") continue; // nothing is painted
    const fill = effectiveFill(el);
    if (fill && fill.a === 0) continue; // invisible
    const box = transformed(el, root) ? null : boxOf(el);
    // Fail-safe: a visible shape that cannot be placed (moved by a transform, a path with arcs or relative
    // commands) might lie behind any text, so no text of the diagram is judged at all.
    if (!box) return;
    // A fill that is not a plain colour (gradient, pattern, unknown keyword) still covers what lies under it: it
    // takes the text that lies in it, and the text stays as it is, instead of being compared with the background.
    shapes.push({ fill, opaque: !!fill && fill.a === 1, box, area: (box[2] - box[0]) * (box[3] - box[1]) });
  }
  if (!shapes.length) return;
  for (const text of svg.querySelectorAll("text")) {
    const color = parseColor(text.getAttribute("fill"));
    // only the engine's theme colour is replaced: an author's explicit colour stays
    if (!color || color.r !== themeText.r || color.g !== themeText.g || color.b !== themeText.b || transformed(text, root)) continue;
    const x = parseFloat(text.getAttribute("x"));
    const y = parseFloat(text.getAttribute("y")) - 0.3 * (parseFloat(text.getAttribute("font-size")) || 14);
    if (Number.isNaN(x) || Number.isNaN(y)) continue;
    const points = probes(text, x, y);
    let best = null;
    for (const s of shapes) {
      if (!points.every(([px, py]) => contains(s, px, py))) continue;
      if (!best || s.area <= best.area) best = s; // smallest wins, the later one on a tie (drawn on top)
    }
    if (best && best.opaque && contrast(themeText, best.fill) < MIN_CONTRAST) text.setAttribute("fill", readableOn(best.fill, palette));
  }
}

/** Applies fixTextContrast to an SVG string (the engine output after sanitising). */
export function fixSvgTextContrast(svgText, theme, options) {
  const holder = document.createElement("template");
  holder.innerHTML = svgText;
  const svg = holder.content.querySelector("svg");
  if (!svg) return svgText;
  fixTextContrast(svg, theme, options);
  return holder.innerHTML;
}

/** The fill of a Mermaid shape when it is a plain opaque colour, else null. */
function opaqueFill(el) {
  const style = getComputedStyle(el);
  const fill = parseColor(style.fill || el.getAttribute("fill"));
  if (!fill || fill.a !== 1) return null;
  if (parseFloat(style.fillOpacity || "1") < 1 || parseFloat(style.opacity || "1") < 1) return null;
  return fill;
}

/**
 * Mermaid takes fills and text colours from CSS (theme styles, `classDef`) or inline styles (`style A fill:#f9f`),
 * so they are read from the computed style, which needs the SVG in the document. Each node (and cluster) is
 * one unit: the text inside it (SVG text or HTML labels in a foreignObject) is checked against the node's
 * fill. A readable colour, whoever chose it, stays; the rest gets a colour from the palette. Diagrams
 * whose text is not grouped with its shape (sequence, gantt, pie) are not touched.
 */
export function fixMermaidTextContrast(svgText, palette) {
  const holder = document.createElement("div");
  holder.style.cssText = "position:absolute;left:-99999px;top:0;visibility:hidden";
  holder.innerHTML = svgText;
  document.body.appendChild(holder);
  try {
    const svg = holder.querySelector("svg");
    if (!svg) return svgText;
    let changed = false;
    for (const node of svg.querySelectorAll("g.node, g.cluster")) {
      // The fill is known only when every shape of the node has the same one. A node of layers (an ER entity: the box
      // and rows of two colours; a class box with a header) would compare each label with the wrong layer, and
      // without layout there is no telling which shape lies behind which label, so such a node is left alone.
      let fill = null;
      let uniform = true;
      for (const shape of node.querySelectorAll("rect, path, polygon, circle, ellipse")) {
        if (shape.closest("foreignObject") || shape.closest("g.node, g.cluster") !== node) continue;
        const own = opaqueFill(shape);
        if (!own) {
          // painted, but not with a plain opaque colour (gradient, translucent): the node has a layer of unknown colour
          const painted = (getComputedStyle(shape).fill || shape.getAttribute("fill") || "none").trim().toLowerCase();
          if (painted !== "none" && painted !== "transparent") uniform = false;
          continue;
        }
        if (!fill) fill = own;
        else if (own.r !== fill.r || own.g !== fill.g || own.b !== fill.b) uniform = false;
      }
      if (!fill || !uniform) continue;
      const fix = (el, prop, set) => {
        const color = parseColor(getComputedStyle(el)[prop]);
        if (!color || color.a === 0 || contrast(fill, color) >= MIN_CONTRAST) return;
        set(readableOn(fill, palette));
        changed = true;
      };
      // a nested node or cluster is judged against its own fill
      const own = (el) => el.closest("g.node, g.cluster") === node;
      for (const text of node.querySelectorAll("text, text tspan")) {
        if (!own(text)) continue;
        fix(text, "fill", (c) => text.style.setProperty("fill", c, "important"));
      }
      for (const label of node.querySelectorAll("foreignObject span, foreignObject p, foreignObject div")) {
        if (!own(label)) continue;
        fix(label, "color", (c) => label.style.setProperty("color", c, "important"));
      }
    }
    return changed ? svg.outerHTML : svgText;
  } finally {
    holder.remove();
  }
}
