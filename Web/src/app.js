// Browser entry of the preview (runs in WKWebView, loaded from note62://app/).
// API for Swift (window.note62): update(payload), scrollToLine(line), setTheme(name), whenIdle(),
// firstVisibleLine(). Messages to Swift go through webkit.messageHandlers.note62.

import DOMPurify from "dompurify";
import morphdom from "morphdom";
import { renderMarkdown } from "./render.js";
import { sanitize } from "./sanitize.js";
import { localISODate, own, safePdfURL } from "./util.js";
import { hydrateDiagrams, sourceOf, setTheme as setDiagramTheme, stats as diagramStats, whenIdle as diagramsIdle } from "./diagrams.js";
import { LineIndex } from "./lineindex.js";
import { markOverdue } from "./hydrate.js";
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
let shown = { rev: null, note: "" };

/** Messages that refer to source lines say which revision of which note the page was rendered from. */
const forDocument = (message) => ({ ...message, rev: shown.rev, note: shown.note });
let seq = 0;

/** Keeps the element at the top of the viewport where it is while content above changes. */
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

function withScrollAnchor(fn) {
  const anchor = pickAnchor();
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

function morphContent(fragment) {
  const wrap = document.createElement("div");
  wrap.id = "content";
  wrap.appendChild(fragment);
  morphdom(content, wrap, {
    childrenOnly: true,
    onBeforeElUpdated(from, to) {
      if (from.isEqualNode(to)) return false;
      // diagrams: keep the rendered SVG while the same (or a re-rendering) source is shown
      if (from.classList.contains("diagram") && to.classList.contains("diagram")) {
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
  });
}

function copyAttrs(from, to, names) {
  for (const n of names) {
    const v = to.getAttribute(n);
    if (v === null) from.removeAttribute(n);
    else if (from.getAttribute(n) !== v) from.setAttribute(n, v);
  }
}

function hydrateStatic(today) {
  markOverdue(content, today);
  for (const el of content.querySelectorAll(".embed-pdf:not([data-ready])")) {
    const url = safePdfURL(el.dataset.src, el.dataset.page);
    el.dataset.ready = "1";
    if (!url) continue; // forged placeholder (user HTML): leave the fallback link, no frame
    const frame = document.createElement("iframe");
    frame.className = "pdf-frame";
    // no scripts, no top navigation, no forms: a PDF needs none of them
    frame.setAttribute("sandbox", "allow-same-origin");
    frame.src = url;
    frame.setAttribute("loading", "lazy");
    el.replaceChildren(frame);
  }
}

async function update(payload) {
  const my = ++seq;
  const t0 = performance.now();
  labels = payload.labels && typeof payload.labels === "object" ? payload.labels : labels;
  // which document revision (and note) this DOM shows: line-bound messages carry it so Swift can drop stale ones
  shown = { rev: Number.isInteger(payload.rev) ? payload.rev : null, note: String(payload.notePath || "") };
  // "today" comes from Swift (TaskEditing.todayString, local calendar) so both sides agree
  const today = /^\d{4}-\d{2}-\d{2}$/.test(payload.today || "") ? payload.today : localISODate();
  const theme = payload.theme || systemTheme();
  setDiagramTheme(theme, labels);

  const html = renderMarkdown(payload.text, {
    notePath: payload.notePath || "",
    links: payload.links || {},
    notes: payload.notes || {},
    noteLinks: payload.noteLinks || {},
    labels,
    taskViews: payload.taskViews,
  });
  const t1 = performance.now();
  const fragment = sanitize(DOMPurify, html, { RETURN_DOM_FRAGMENT: true });
  const t2 = performance.now();
  withScrollAnchor(() => {
    morphContent(fragment);
    hydrateStatic(today);
  });
  lineIndex.invalidate();
  const t3 = performance.now();
  // diagrams: cache hits are applied synchronously, new ones render in the background
  const diagrams = hydrateDiagrams(content, (apply) => withScrollAnchor(apply));
  const t4 = performance.now();
  const timings = {
    render: round(t1 - t0),
    sanitize: round(t2 - t1),
    morph: round(t3 - t2),
    diagrams: round(t4 - t3),
    total: round(t4 - t0),
    htmlBytes: html.length,
    elements: content.getElementsByTagName("*").length,
  };
  diagrams.then(() => {
    if (my === seq) post({ type: "diagramsDone", ms: round(performance.now() - t0), stats: { ...diagramStats } });
  });
  post({ type: "rendered", timings });
  return timings;
}

const round = (n) => Math.round(n * 100) / 100;

function setTheme(name) {
  setDiagramTheme(name, labels);
  document.documentElement.dataset.theme = name;
  // diagrams need a re-render in the other theme
  hydrateDiagrams(content, (apply) => withScrollAnchor(apply));
}

window.matchMedia?.("(prefers-color-scheme: dark)").addEventListener?.("change", (e) => setTheme(e.matches ? "dark" : "light"));

// ---- interaction -------------------------------------------------------------------------

/** data-line is user-controllable through raw HTML: only a non-negative integer is a source line. */
function sourceLine(el) {
  const n = Number(el.dataset.line);
  return Number.isInteger(n) && n >= 0 ? n : null;
}

document.addEventListener("click", (event) => {
  const target = event.target instanceof Element ? event.target : null;
  if (!target) return;

  const circle = target.closest("button.task-circle");
  if (circle) {
    const li = circle.closest("li.task");
    const line = li ? sourceLine(li) : null;
    if (line !== null && !li.closest(".transclusion")) {
      post(forDocument({ type: "toggleTask", line, state: circle.dataset.state }));
    }
    event.preventDefault();
    return;
  }

  const link = target.closest("a");
  if (!link) return;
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
    post({
      type: "openNote",
      target: link.dataset.target || "",
      path: link.dataset.path || null,
      fragment: link.dataset.fragment || "",
    });
  }
});

document.addEventListener("dblclick", (event) => {
  const el = event.target instanceof Element ? event.target.closest("[data-line]") : null;
  const line = el ? sourceLine(el) : null;
  if (line !== null) post(forDocument({ type: "editLine", line }));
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
  scrollToLine: (line) => lineIndex.scrollToLine(line),
  firstVisibleLine: () => lineIndex.lineAtTop(),
  whenIdle: () => diagramsIdle(),
  stats: () => ({ ...diagramStats }),
  info: () => ({ scrollY: window.scrollY, height: document.documentElement.scrollHeight, elements: content.getElementsByTagName("*").length }),
};

document.documentElement.dataset.theme = systemTheme();
post({ type: "ready" });
