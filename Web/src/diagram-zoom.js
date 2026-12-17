// Full-size view of a shrunk diagram. A `.diagram` whose SVG is rendered smaller than its natural size
// (the stylesheet scales it down to the column) gets a zoom-in cursor; a click, Enter or Space opens the
// diagram at 100% in an overlay inside the page. Generic: any `.diagram` with an SVG child qualifies, the
// kind of diagram is irrelevant. A diagram that is not shrunk, or whose natural size is unknown, is left alone.
//
// Why an overlay in the page and not a native window: it needs no message to the app, works the same on
// macOS and iOS, takes the theme variables and the sanitised SVG already in the page, and leaves the CSP as is.

import { isEditClick } from "./selection.js";
import { own } from "./util.js";

const TOLERANCE = 1.5; // px: sub-pixel layout must not count as shrunk
const UNITS = { px: 1, pt: 4 / 3, pc: 16, in: 96, cm: 96 / 2.54, mm: 96 / 25.4 };

/** A length attribute in CSS px (`300`, `300px`, `62pt`); null for `100%`, `em`, empty or invalid values. */
export function lengthPx(value) {
  const m = /^\s*(\d+(?:\.\d+)?)\s*(px|pt|pc|in|cm|mm)?\s*$/i.exec(value || "");
  if (!m) return null;
  const px = parseFloat(m[1]) * UNITS[(m[2] || "px").toLowerCase()];
  return px > 0 ? px : null;
}

/** Natural size of an SVG in px (`height` may be null), or null when it cannot be told. */
export function naturalSize(svg) {
  const box = (svg.getAttribute("viewBox") || "").trim().split(/[\s,]+/).map(Number);
  const view = box.length === 4 && box[2] > 0 && box[3] > 0 && box.every(Number.isFinite) ? box : null;
  let width = lengthPx(svg.getAttribute("width")) ?? lengthPx(svg.style.width);
  let height = lengthPx(svg.getAttribute("height")) ?? lengthPx(svg.style.height);
  if (width === null) {
    // `width="100%"` with `max-width: 1234px` (Mermaid): the maximum is the natural width
    width = lengthPx(svg.style.maxWidth) ?? (view ? view[2] : null);
    height = null;
  }
  if (width === null) return null;
  if (height === null && view) height = (width * view[3]) / view[2];
  return { width, height };
}

/** True when the diagram is rendered narrower than its natural width. */
export function isShrunk(naturalWidth, renderedWidth) {
  return renderedWidth > 0 && naturalWidth - renderedWidth > TOLERANCE;
}

function svgOf(diagram) {
  return diagram.querySelector(":scope > .diagram-body > svg") || diagram.querySelector(":scope > svg");
}

/** Natural size of the diagram when it is shrunk, otherwise null. */
function shrunkSize(diagram) {
  if (diagram.classList.contains("has-error")) return null;
  const svg = svgOf(diagram);
  if (!svg) return null;
  const size = naturalSize(svg);
  return size && isShrunk(size.width, svg.getBoundingClientRect().width) ? size : null;
}

/**
 * Gives the clone ids of its own and rewrites every reference to them (Mermaid scopes its embedded CSS with
 * `#<root id>` and points markers to `url(#<root id>_...)`), so the clone is styled like the original and the
 * document keeps unique ids.
 */
export function uniqueIds(svg) {
  const rootId = svg.id;
  if (!rootId) return;
  // ids of this diagram all start with the root id; a digit after it would be another diagram's id
  const pattern = new RegExp(`${rootId.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?!\\d)`, "g");
  const suffixed = (text) => text.replace(pattern, `${rootId}-full`);
  for (const el of [svg, ...svg.querySelectorAll("*")]) {
    for (const attr of Array.from(el.attributes)) {
      if (attr.name === "id" || attr.value.includes(rootId)) el.setAttribute(attr.name, suffixed(attr.value));
    }
    if (el.localName === "style" && el.textContent.includes(rootId)) el.textContent = suffixed(el.textContent);
  }
}

/** A copy of the rendered SVG at its natural size, with ids of its own. */
function fullSizeClone(svg, size) {
  const clone = svg.cloneNode(true);
  clone.style.width = `${size.width}px`;
  clone.style.height = size.height ? `${size.height}px` : "auto";
  clone.style.maxWidth = "none";
  uniqueIds(clone);
  return clone;
}

/** Elements of the dialog that take focus, in order: the panel, links of the diagram, the close button. */
function focusables(root) {
  const links = Array.from(root.querySelectorAll(".diagram-zoom-panel a")).filter((a) => a.hasAttribute("href") || a.hasAttribute("xlink:href"));
  return [root.querySelector(".diagram-zoom-panel"), ...links, root.querySelector(".diagram-zoom-close")];
}

/** Escape closes the view wherever the focus is (a click on a non-focusable part of the page moves it out). */
function escapeCloses(event) {
  if (event.key === "Escape" && overlay) {
    event.preventDefault();
    close();
  }
}

let overlay = null;
let source = null; // the SVG of the page the clone was made from
let opener = null;

export function isOpen() {
  return overlay !== null;
}

export function close() {
  if (!overlay) return;
  overlay.remove();
  document.removeEventListener("keydown", escapeCloses, true);
  overlay = null;
  source = null;
  const back = opener;
  opener = null;
  if (back && back.isConnected) back.focus({ preventScroll: true });
}

/**
 * The page replaced the SVG the view was made from (the diagram was rendered again, e.g. after a theme change):
 * the clone is rebuilt from the new one, or the view closes when the diagram is no longer shrunk.
 */
function resync() {
  if (!overlay || !opener) return;
  if (!opener.isConnected) return close();
  const svg = svgOf(opener);
  if (svg === source) return;
  const size = shrunkSize(opener);
  if (!size) return close();
  const panel = overlay.querySelector(".diagram-zoom-panel");
  const old = panel.querySelector("svg");
  const hadFocus = old && old.contains(document.activeElement);
  old?.replaceWith(fullSizeClone(svg, size));
  source = svg;
  if (hadFocus) panel.focus({ preventScroll: true });
}

/** Opens the full-size view of `diagram`; false when the diagram is not shrunk. */
export function open(diagram, labels = {}) {
  const size = shrunkSize(diagram);
  if (!size) return false;
  close();
  const clone = fullSizeClone(svgOf(diagram), size);

  const root = document.createElement("div");
  root.className = "diagram-zoom";
  root.setAttribute("role", "dialog");
  root.setAttribute("aria-modal", "true");
  const label = own(labels, "diagramZoom") || "Diagram at full size";
  root.setAttribute("aria-label", label);
  const panel = document.createElement("div");
  panel.className = "diagram-zoom-panel";
  panel.tabIndex = 0;
  panel.appendChild(clone);
  const button = document.createElement("button");
  button.type = "button";
  button.className = "diagram-zoom-close";
  const closeLabel = own(labels, "diagramZoomClose") || "Close";
  button.setAttribute("aria-label", closeLabel);
  button.title = closeLabel;
  button.textContent = "×";
  button.addEventListener("click", close);
  root.append(panel, button);
  // a click outside of the panel closes; the panel itself (scrolling, selecting) stays open
  root.addEventListener("click", (event) => {
    if (event.target === root) close();
  });
  root.addEventListener("keydown", (event) => {
    if (event.key === "Escape") {
      event.preventDefault();
      event.stopPropagation();
      close();
    } else if (event.key === "Tab") {
      // focus stays in the dialog and wraps only at its ends; between them the browser moves it
      const order = focusables(root);
      const at = order.indexOf(document.activeElement);
      const target = at === -1 ? order[0] : event.shiftKey && at === 0 ? order[order.length - 1] : !event.shiftKey && at === order.length - 1 ? order[0] : null;
      if (target) {
        event.preventDefault();
        target.focus();
      }
    }
  });
  // following a link of the diagram (anchor in the note, wikilink, note link) leaves the view: the page
  // handles the click after this listener, so the target is revealed instead of hidden behind the dialog;
  // an external link opens in the browser and the view stays
  root.addEventListener("click", (event) => {
    const link = event.target instanceof Element ? event.target.closest("a") : null;
    if (link && root.contains(link) && !link.dataset.external) close();
  });
  document.addEventListener("keydown", escapeCloses, true);
  document.body.appendChild(root);
  overlay = root;
  opener = diagram;
  source = svgOf(diagram);
  panel.focus({ preventScroll: true });
  return true;
}

/** Marks every diagram under `root` that is shrunk as zoomable (and unmarks the others). */
export function refresh(root, labels = {}) {
  for (const diagram of root.querySelectorAll(".diagram")) {
    if (shrunkSize(diagram)) {
      diagram.classList.add("zoomable");
      diagram.tabIndex = 0;
      diagram.setAttribute("role", "button");
      diagram.setAttribute("aria-label", own(labels, "diagramZoom") || "Diagram at full size");
    } else if (diagram.classList.contains("zoomable")) {
      diagram.classList.remove("zoomable");
      diagram.removeAttribute("tabindex");
      diagram.removeAttribute("role");
      diagram.removeAttribute("aria-label");
    }
  }
}

/**
 * Wires the behaviour to the preview `content` element. `getLabels` returns the current localised labels.
 * The decision is recomputed when the content changes (diagram rendered or re-rendered), when its width
 * changes and when a folded section opens.
 */
export function initDiagramZoom(content, getLabels = () => ({})) {
  let frame = 0;
  const schedule = () => {
    if (frame) return;
    frame = requestAnimationFrame(() => {
      frame = 0;
      refresh(content, getLabels());
    });
  };
  // childList only: setting our own attributes must not trigger another pass
  new MutationObserver(() => {
    // the diagram the view was opened from is gone or drawn again: no stale view
    resync();
    schedule();
  }).observe(content, { childList: true, subtree: true });
  if (typeof ResizeObserver !== "undefined") new ResizeObserver(schedule).observe(content);
  content.addEventListener("toggle", schedule, true);

  content.addEventListener("click", (event) => {
    const target = event.target instanceof Element ? event.target : null;
    const diagram = target ? target.closest(".diagram.zoomable") : null;
    if (!diagram || event.defaultPrevented || isEditClick(event)) return;
    // links inside the diagram and a text selection keep their own behaviour
    if (target.closest("a")) return;
    if (String(window.getSelection() || "") !== "") return;
    open(diagram, getLabels());
  });
  content.addEventListener("keydown", (event) => {
    if (event.target instanceof Element && event.target.classList.contains("zoomable") && (event.key === "Enter" || event.key === " ")) {
      event.preventDefault();
      open(event.target, getLabels());
    }
  });
  schedule();
}
