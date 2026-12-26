// Browser entry of the preview (runs in WKWebView, loaded from note62://app/).
// API for Swift (window.note62): update(payload), scrollToLine(line), setTheme(name), setThemeVariables(vars),
// whenIdle(), firstVisibleLine(), verify(). Messages to Swift go through webkit.messageHandlers.note62.

import DOMPurify from "dompurify";
import morphdom from "morphdom";
import { canonicalChildren } from "./canon.js";
import { PreviewDocument } from "./preview-doc.js";
import { renderMarkdown } from "./render.js";
import { sanitize } from "./sanitize.js";
import { tagAt } from "./tag-click.js";
import { localISODate, safePdfURL } from "./util.js";
import { hydrateDiagrams, sourceOf, setTheme as setDiagramTheme, stats as diagramStats, whenIdle as diagramsIdle } from "./diagrams.js";
import { LineIndex } from "./lineindex.js";
import { markOverdue, markOverdueIn } from "./hydrate.js";
import { applyPatch, validTheme } from "./bridge.js";
import { describeContext, sourceLine, viewTaskRef } from "./context-menu.js";
import { installEditClick } from "./edit-click.js";
import { selectionLines } from "./selection.js";
import { close as closeDiagramZoom, initDiagramZoom } from "./diagram-zoom.js";
import "./preview.css";

const content = document.getElementById("content");
const lineIndex = new LineIndex(content);
// folding or unfolding a callout changes which blocks are rendered
content.addEventListener("toggle", () => lineIndex.invalidate(), true);

function post(message) {
  try {
    window.webkit.messageHandlers.note62.postMessage(message);
  } catch {
    // opened in a plain browser (development): ignore
  }
}

function systemTheme() {
  return window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
}

let labels = {};
// a shrunk diagram opens at full size on click
initDiagramZoom(content, () => labels);
let shown = { rev: null, note: "" };

/** Messages that refer to source lines say which revision of which note the page was rendered from. */
const forDocument = (message) => ({ ...message, rev: shown.rev, note: shown.note });
let seq = 0;

/** Keeps the element at the top of the viewport where it is while content above changes (full re-render). */
function pickAnchor() {
  // morphdom keeps elements with an id (headings, block ids) but reuses unkeyed ones by position,
  // so the nearest element with an id above the viewport top is the reliable anchor
  // elements inside a folded <details> have no box (top 0) and would break the binary search
  const ids = Array.from(content.querySelectorAll("[id]")).filter((e) => e.getClientRects().length > 0);
  let lo = 0;
  let hi = ids.length - 1;
  let found = -1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (ids[mid].getBoundingClientRect().top <= 1) {
      found = mid;
      lo = mid + 1;
    } else hi = mid - 1;
  }
  return found >= 0 ? ids[found] : lineIndex.firstVisibleElement();
}

/**
 * Runs `fn` (a DOM change) and compensates the scroll position. `hint` is given for an incremental update: only
 * the nodes in `hint.nodes` change, the element `hint.after` follows them. When that element is above the top
 * of the viewport, the changed blocks are above it too and it is the anchor; otherwise nothing above the
 * viewport moves and no correction is needed. (No scan of the document: a note of 1 MB has 10^4 blocks.)
 */
function withScrollAnchor(fn, hint) {
  let anchor;
  if (hint) {
    anchor = hint.after && hint.after.getBoundingClientRect().top <= 1 ? hint.after : null;
  } else {
    anchor = pickAnchor();
  }
  const before = anchor ? anchor.getBoundingClientRect().top : 0;
  fn();
  if (anchor && anchor.isConnected) {
    const delta = anchor.getBoundingClientRect().top - before;
    window.__anchorInfo = { tag: anchor.tagName, line: anchor.dataset.line, before, delta, y: window.scrollY };
    if (Math.abs(delta) > 0.5) window.scrollBy(0, delta);
  } else {
    window.__anchorInfo = { gone: !!anchor, y: window.scrollY };
  }
}

const morphOptions = {
  onBeforeElUpdated(from, to) {
    if (from.isEqualNode(to)) return false;
    // diagrams: keep the rendered SVG while the same (or a re-rendering) source is shown
    if (from.classList.contains("diagram") && to.classList.contains("diagram")) {
      // a diagram without data-hash (waiting for an `!include`, or its error) is never hydrated: its markup is
      // the content, so it is updated like any element, and a stale SVG goes
      if (!from.dataset.hash || !to.dataset.hash) {
        delete from._src;
        return true;
      }
      if (from.dataset.hash === to.dataset.hash && from.dataset.done === from.dataset.hash) {
        copyAttrs(from, to, ["data-line", "data-line-end"]);
        return false;
      }
      copyAttrs(from, to, ["data-line", "data-line-end", "data-hash", "data-kind"]);
      from._src = sourceOf(to);
      return false; // stale SVG stays until the new one is ready (no flicker)
    }
    if (from.classList.contains("embed-pdf") && to.classList.contains("embed-pdf") && from.dataset.src === to.dataset.src && from.dataset.page === to.dataset.page) {
      copyAttrs(from, to, ["data-line", "data-line-end"]);
      return false;
    }
    if (from.tagName === "DETAILS") to.open = from.open; // folded state belongs to the user
    return true;
  },
};

function copyAttrs(from, to, names) {
  for (const n of names) {
    const v = to.getAttribute(n);
    if (v === null) from.removeAttribute(n);
    else if (from.getAttribute(n) !== v) from.setAttribute(n, v);
  }
}

const deps = { sanitize: (html) => sanitize(DOMPurify, html, { RETURN_DOM_FRAGMENT: true }), morphdom, morphOptions };
const doc = new PreviewDocument(content, deps);

/** What Swift handed over last: the text, and the environment (links, notes, labels ...) of the render. */
let current = { text: "", note: null, env: null, today: null, time: "" };

/** Static post-processing of nodes that were just rendered (`nodes` null: the whole page). */
function hydrateStatic(nodes, today, time) {
  const roots = nodes === null ? [content] : nodes.filter((n) => n.nodeType === 1);
  if (nodes === null) markOverdue(content, today, time, labels);
  else markOverdueIn(roots, today, time, labels);
  for (const root of roots) {
    const placeholders = root.matches(".embed-pdf:not([data-ready])") ? [root] : [];
    for (const el of root.querySelectorAll(".embed-pdf:not([data-ready])")) placeholders.push(el);
    for (const el of placeholders) {
      const url = safePdfURL(el.dataset.src, el.dataset.page);
      el.dataset.ready = "1";
      if (!url) continue; // forged placeholder (user HTML): leave the fallback link, no frame
      const frame = document.createElement("iframe");
      frame.className = "pdf-frame";
      // No `sandbox` attribute: a sandboxed frame has the plug-in flag off and WebKit draws no PDF in it (#831).
      // The frame is isolated by its origin (note62://vault) and the response forbids scripts (PreviewSchemeHandler).
      frame.src = url;
      frame.setAttribute("loading", "lazy");
      el.replaceChildren(frame);
    }
  }
}

let elementCount = 0;

async function update(payload) {
  const my = ++seq;
  const t0 = performance.now();
  // the text arrives whole, or as the change against the text the page already holds
  const text = typeof payload.text === "string" ? payload.text : applyPatch(current.text, payload.patch, shown.rev);
  const note = typeof payload.notePath === "string" ? payload.notePath : "";
  let envChanged = false;
  if (payload.environment && typeof payload.environment === "object") {
    const e = payload.environment;
    labels = e.labels && typeof e.labels === "object" ? e.labels : {};
    current.env = { links: e.links || {}, notes: e.notes || {}, noteLinks: e.noteLinks || {}, taskViews: e.taskViews, viewBlocks: e.viewBlocks, diagramIncludes: e.diagramIncludes, strictLineBreaks: e.strictLineBreaks === true };
    envChanged = true;
  }
  if (!current.env) {
    current.env = { links: {}, notes: {}, noteLinks: {} };
    envChanged = true;
  }
  if (note !== current.note) closeDiagramZoom(); // the full-size view belongs to the note it was opened in
  if (note !== current.note) envChanged = true; // links in the note resolve relative to its path
  // which document revision (and note) this DOM shows: line-bound messages carry it so Swift can drop stale ones
  shown = { rev: Number.isInteger(payload.rev) ? payload.rev : null, note };
  // "today" comes from Swift (the local calendar of the task editor), so both sides agree
  const today = /^\d{4}-\d{2}-\d{2}$/.test(payload.today || "") ? payload.today : localISODate();
  // the minute now (HH:MM) from Swift as well: a due time that has come makes the date overdue
  const time = /^\d{2}:\d{2}$/.test(payload.time || "") ? payload.time : "";
  const todayChanged = today !== current.today || time !== current.time;
  const theme = payload.theme || document.documentElement.dataset.theme || systemTheme();
  setDiagramTheme(theme, labels);

  if (envChanged) current.renderEnv = { notePath: note, ...current.env, labels, lineMarks: true };
  const t1 = performance.now();
  const result = doc.update(text, current.renderEnv, {
    envChanged,
    around: (fn, hint) => withScrollAnchor(fn, hint),
  });
  const t2 = performance.now();
  current = { ...current, text, note, today, time };

  const scope = result.changed;
  hydrateStatic(scope === null || todayChanged ? null : scope, today, time);
  lineIndex.invalidate();
  // the position the host wants the page at (side by side: where the editor is): set before the page is shown,
  // so the preview never appears at the top and then jumps
  if (typeof payload.scrollLine === "number" && Number.isFinite(payload.scrollLine) && payload.scrollLine >= 0) {
    lineIndex.scrollToLine(payload.scrollLine);
  }
  // diagrams: cache hits are applied synchronously, new ones render in the background
  const diagrams = hydrateDiagrams(content, (apply) => withScrollAnchor(apply), scope);
  const t3 = performance.now();
  if (result.mode !== "incremental" && result.mode !== "none") elementCount = content.getElementsByTagName("*").length;
  const timings = {
    mode: result.mode,
    prepare: round(t1 - t0),
    render: round(t2 - t1),
    hydrate: round(t3 - t2),
    total: round(t3 - t0),
    elements: elementCount,
    blocks: doc.blocks ? doc.blocks.length : 0,
    windowChars: result.window ? result.window.chars : 0,
  };
  diagrams.then(() => {
    if (my === seq) post({ type: "diagramsDone", ms: round(performance.now() - t0), stats: { ...diagramStats } });
  });
  post({ type: "rendered", timings });
  // the lines of the selection may have moved with the text (the revision of the message says which text they are of)
  if (postedSelection !== "") postSelection(true);
  return timings;
}

const round = (n) => Math.round(n * 100) / 100;

/** `light`, `dark`, or anything else for the system setting. */
let schemeRequest = "system";
function setTheme(requested) {
  schemeRequest = requested === "light" || requested === "dark" ? requested : "system";
  const name = schemeRequest === "system" ? systemTheme() : schemeRequest;
  setDiagramTheme(name, labels);
  document.documentElement.dataset.theme = name;
  // diagrams need a re-render in the other theme
  hydrateDiagrams(content, (apply) => withScrollAnchor(apply));
}

// CSS variables of the app theme (--n62-*), set one by one on the root element: a value is a single
// property value, so it cannot carry a rule or a second declaration.
let appliedVariables = [];
function setThemeVariables(variables) {
  const entries = variables && typeof variables === "object" ? Object.entries(variables) : [];
  const accepted = entries.filter(([name, value]) => validTheme(name, value));
  const style = document.documentElement.style;
  for (const name of appliedVariables) style.removeProperty(name);
  for (const [name, value] of accepted) style.setProperty(name, value);
  appliedVariables = accepted.map(([name]) => name);
  return { applied: accepted.length, rejected: entries.length - accepted.length };
}

window.matchMedia?.("(prefers-color-scheme: dark)").addEventListener?.("change", () => {
  if (schemeRequest === "system") setTheme("system");
});

// ---- interaction -------------------------------------------------------------------------

// the text the page shows, rendered again with the source positions (for a click that goes to the editor: not for every render)
function positionedTwin() {
  if (typeof current.text !== "string" || !current.renderEnv) return null;
  return sanitize(DOMPurify, renderMarkdown(current.text, { ...current.renderEnv, srcPos: true }), { RETURN_DOM_FRAGMENT: true });
}

installEditClick(document, { post: (message) => post(forDocument(message)), twin: positionedTwin });

// Which of the pictures of one file in this note a picture is (from 0, in the order of the text), so that the host
// finds its embed. A picture of an embedded note is not one of them.
function occurrenceOf(picture) {
  if (picture.closest(".transclusion")) return {};
  const same = Array.from(content.querySelectorAll("img[data-path]")).filter(
    (other) => other.dataset.path === picture.dataset.path && !other.closest(".transclusion")
  );
  const occurrence = same.indexOf(picture);
  return occurrence < 0 ? {} : { occurrence };
}

document.addEventListener("click", (event) => {
  const target = event.target instanceof Element ? event.target : null;
  if (!target) return;

  const circle = target.closest("button.task-circle");
  if (circle) {
    const li = circle.closest("li.task");
    const viewItem = circle.closest("li[data-task-block]");
    if (viewItem && viewItem.closest(".tasks-view")) {
      // A task of a ```tasks block: it may be in another note, so the message carries that note and the line. They
      // are not read from the page (raw HTML of a note could forge them) but looked up in what Swift supplied.
      const ref = viewTaskRef(viewItem, current.env && current.env.taskViews);
      if (ref) post(forDocument({ type: "toggleViewTask", ...ref }));
      event.preventDefault();
      return;
    }
    const line = li ? sourceLine(li) : null;
    if (line !== null && !li.closest(".transclusion")) {
      post(forDocument({ type: "toggleTask", line, state: circle.dataset.state }));
    }
    event.preventDefault();
    return;
  }

  // ```view blocks: a note of the view, or the button that opens it in the window. Both are answered from what Swift
  // supplied (env.viewBlocks): the page only says which block and which item, never a path.
  const viewButton = target.closest("button.view-open");
  const viewLink = viewButton ? null : target.closest("a.view-note");
  const viewBlock = (viewButton || viewLink) && (viewButton || viewLink).closest(".view-block");
  if (viewBlock) {
    event.preventDefault();
    const key = viewBlock.dataset.viewBlock;
    const views = current.env && current.env.viewBlocks;
    const data = typeof key === "string" && views && Object.hasOwn(views, key) ? views[key] : null;
    if (!data) return;
    if (viewButton) {
      post(forDocument({ type: "openViewBlock", key }));
    } else {
      const path = Array.isArray(data.notes) ? data.notes[Number(viewLink.dataset.viewNote)] : null;
      if (typeof path === "string") post({ type: "openNote", target: path, path, fragment: "" });
    }
    return;
  }

  const tag = tagAt(target);
  if (tag !== null) {
    // Not when the click ends a selection: the reader is marking text.
    if (String(window.getSelection() || "") === "") post({ type: "openTag", name: tag });
    return;
  }

  const link = target.closest("a");
  if (!link) {
    // a tap on a picture of the vault: the host opens it when it is a drawing (docs/05)
    const picture = target.closest("img[data-path]");
    if (picture && String(window.getSelection() || "") === "") {
      post({ type: "openImage", path: picture.dataset.path, ...occurrenceOf(picture) });
      return;
    }
    // a click on a table from a CSV file (not on a link in a cell, not a selection) opens the file (docs/22)
    const csv = target.closest(".csv-embed");
    if (csv && csv.dataset.path && String(window.getSelection() || "") === "") {
      post({ type: "openNote", target: csv.dataset.title || "", path: csv.dataset.path, fragment: "" });
    }
    return;
  }
  const href = link.getAttribute("href") || "";
  if (href.startsWith("#") && href.length > 1) {
    // in-page anchors (table of contents, footnotes, [[#Heading]]) are scrolled here: the document keeps
    // an empty location.hash, so WebKit never re-applies a fragment scroll over later morphdom updates
    event.preventDefault();
    let id = href.slice(1);
    try {
      id = decodeURIComponent(id);
    } catch {
      // keep the raw id
    }
    const el = document.getElementById(id);
    if (el) {
      // a target inside a folded callout: unfold the ancestors first, otherwise there is nothing to scroll to
      for (let d = el.closest("details"); d; d = d.parentElement && d.parentElement.closest("details")) d.open = true;
      lineIndex.invalidate();
      el.scrollIntoView({ block: "start" });
    }
    return;
  }
  if (link.dataset.external) {
    event.preventDefault();
    post({ type: "openURL", url: link.getAttribute("href") });
    return;
  }
  if (link.classList.contains("wikilink") || link.classList.contains("md-link") || link.classList.contains("embed-file")) {
    event.preventDefault();
    // The source link of a task in a ```tasks block opens the note at the line of the task.
    const taskLine = link.classList.contains("task-note") ? Number(link.dataset.taskLine) : NaN;
    if (Number.isInteger(taskLine) && taskLine >= 0 && link.dataset.path) {
      post({ type: "openNoteAtLine", path: link.dataset.path, line: taskLine });
      return;
    }
    post({
      type: "openNote",
      target: link.dataset.target || "",
      path: link.dataset.path || null,
      fragment: link.dataset.fragment || "",
    });
  }
});

// Return on a tag that has the keyboard focus is a click, as on a link.
document.addEventListener("keydown", (event) => {
  const target = event.target;
  if (event.key !== "Enter" || !(target instanceof Element) || !target.matches("span.tag")) return;
  event.preventDefault();
  target.click();
});

// The native menu of the app replaces the one of the web view (macOS only: the host sets `note62NativeMenu`; on iOS
// the system menu stays). The page describes what is under the pointer and the host shows the menu.
document.addEventListener("contextmenu", (event) => {
  if (!window.note62NativeMenu) return;
  const target = event.target instanceof Element ? event.target : null;
  if (!target) return;
  event.preventDefault();
  post(forDocument({ type: "contextMenu", ...describeContext(target, current.env, String(window.getSelection() || "")) }));
});

// What is selected, as source lines: the host takes the editor to it (⌘E) and copies its Markdown. Double and triple
// click, dragging, ⇧-click and ⌘A are the selection of the web view itself.
let selectionTimer = null;
let postedSelection = "";
function postSelection(force) {
  clearTimeout(selectionTimer);
  const lines = selectionLines(window.getSelection(), content);
  const key = lines ? `${lines.start}-${lines.end}` : "";
  if (!force && key === postedSelection) return;
  postedSelection = key;
  post(forDocument({ type: "selection", start: lines ? lines.start : null, end: lines ? lines.end : null }));
}
document.addEventListener("selectionchange", () => {
  clearTimeout(selectionTimer);
  selectionTimer = setTimeout(() => postSelection(false), 60);
});

let scrollTimer = null;
window.addEventListener(
  "scroll",
  () => {
    clearTimeout(scrollTimer);
    scrollTimer = setTimeout(() => post({ type: "scrolled", line: lineIndex.lineAtTop() }), 80);
  },
  { passive: true },
);

window.note62 = {
  update,
  setTheme,
  setThemeVariables,
  scrollToLine: (line) => lineIndex.scrollToLine(line),
  firstVisibleLine: () => lineIndex.lineAtTop(),
  whenIdle: () => diagramsIdle(),
  stats: () => ({ ...diagramStats }),
  info: () => ({ scrollY: window.scrollY, height: document.documentElement.scrollHeight, elements: content.getElementsByTagName("*").length }),
  /** Self-check: is the page what a fresh render of the current text gives? (Used by the self-test.) */
  verify() {
    const root = document.createElement("div");
    const fresh = new PreviewDocument(root, deps);
    fresh.update(current.text, current.renderEnv || { notePath: "", links: {}, notes: {}, noteLinks: {} }, { envChanged: true });
    // the chips are written like the page shows them (hydration after the render)
    markOverdue(root, current.today, current.time, labels);
    const a = canonicalChildren(content);
    const b = canonicalChildren(root);
    let at = 0;
    while (at < a.length && a[at] === b[at]) at++;
    return { equal: a === b, at, shown: a.slice(Math.max(0, at - 60), at + 100), fresh: b.slice(Math.max(0, at - 60), at + 100), mode: doc.last.mode };
  },
};

document.documentElement.dataset.theme = systemTheme();
post({ type: "ready" });
