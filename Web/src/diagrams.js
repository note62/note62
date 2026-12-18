// Mermaid, PlantUML, Graphviz (DOT) and Markmap rendering in the page. All engines are loaded lazily (dynamic import ->
// separate chunk), so a note without diagrams never pays for them. The SVG result is cached by the
// hash of the diagram source (+ theme), so typing elsewhere in the note never re-renders a diagram.
// Errors become a red block in place of the diagram, the rest of the preview keeps working.

import DOMPurify from "dompurify";
import { fixMermaidTextContrast, fixSvgTextContrast } from "./diagram-contrast.js";
import { own } from "./util.js";
import { PURIFY_CONFIG } from "./sanitize.js";

const cache = new Map(); // key -> { html, error }
const CACHE_LIMIT = 200;
let queue = Promise.resolve();
let pendingCount = 0;
let idleWaiters = [];
let theme = "light";
let mermaidPromise = null;
let mermaidTheme = null;
let plantumlPromise = null;
let graphvizPromise = null;
let markmapPromise = null;
let labels = {};
let nextId = 0;
const inflight = new Set();
// shape of util.hashString(): base36 digits, a dash, base36 length
const HASH = /^[0-9a-z]{1,16}-[0-9a-z]{1,8}$/;

export const stats = { rendered: 0, cacheHits: 0, errors: 0, lastMs: {}, samples: [] };

export function setTheme(t, l) {
  if (l) labels = l;
  if (t === theme) return;
  theme = t;
}

export function currentTheme() {
  return theme;
}

export function whenIdle() {
  if (pendingCount === 0) return Promise.resolve();
  return new Promise((resolve) => idleWaiters.push(resolve));
}

function remember(key, value) {
  cache.set(key, value);
  if (cache.size > CACHE_LIMIT) cache.delete(cache.keys().next().value);
}

function errorHTML(message) {
  const title = own(labels, "diagramError") || "Diagram error";
  const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  return `<div class="diagram-error"><strong>${esc(title)}</strong><pre>${esc(message)}</pre></div>`;
}

/**
 * Mermaid 12 themes draw node borders with a linear gradient (`useGradient`) and a drop shadow (`dropShadow`).
 * Both are switched off so every border is one solid theme colour all the way round.
 */
export function mermaidConfig(theme) {
  return {
    startOnLoad: false,
    securityLevel: "strict",
    theme: theme === "dark" ? "dark" : "default",
    fontFamily: "-apple-system, BlinkMacSystemFont, sans-serif",
    themeVariables: { useGradient: false, dropShadow: "none" },
  };
}

async function loadMermaid(theme) {
  mermaidPromise ||= import("mermaid").then((m) => m.default);
  const mermaid = await mermaidPromise;
  if (mermaidTheme !== theme) {
    mermaid.initialize(mermaidConfig(theme));
    mermaidTheme = theme;
  }
  return mermaid;
}

async function renderMermaid(src, theme, ctx) {
  const mermaid = await loadMermaid(theme);
  const id = "mmd-" + nextId++;
  let svg;
  try {
    ({ svg } = await mermaid.render(id, src));
  } finally {
    // mermaid leaves its scratch element in <body> when the source is invalid
    document.getElementById(id)?.remove();
    document.getElementById("d" + id)?.remove();
  }
  // text on a node with a custom fill must stay readable in both themes
  return fixMermaidTextContrast(svg, ctx.palette);
}

async function loadPlantUML() {
  plantumlPromise ||= import("./plantuml-loader.js");
  return plantumlPromise;
}

async function renderPlantUML(src, theme, ctx) {
  const { renderToString } = await loadPlantUML();
  const svg = await new Promise((resolve, reject) => {
    renderToString(src.split("\n"), resolve, (msg) => reject(new Error(String(msg))), { dark: theme === "dark" });
  });
  // the engine output is trusted code, but sanitise anyway: the diagram text is user input
  const clean = DOMPurify.sanitize(svg, { USE_PROFILES: { svg: true, svgFilters: true } });
  // text on a shape with a custom fill must stay readable in both themes
  return fixSvgTextContrast(clean, theme, { palette: ctx.palette });
}

const SANITIZE_SVG = { USE_PROFILES: { svg: true, svgFilters: true } };

function themeText() {
  const v = getComputedStyle(document.documentElement).getPropertyValue("--n62-text").trim();
  return v || (theme === "dark" ? "#f2f2f7" : "#1d1d1f");
}

function themeBackground() {
  const v = getComputedStyle(document.documentElement).getPropertyValue("--n62-background").trim();
  return v || (theme === "dark" ? "#1c1c1e" : "#ffffff");
}

async function renderGraphviz(src, jobTheme, ctx) {
  graphvizPromise ||= import("./graphviz-loader.js");
  const { renderDot } = await graphvizPromise;
  const svg = await renderDot(src, { text: ctx.text });
  // Graphviz writes fills by name or hex; text on a custom fill must stay readable (all shapes share g.graph's transform)
  return fixSvgTextContrast(DOMPurify.sanitize(svg, SANITIZE_SVG), jobTheme, { themeText: ctx.text, palette: ctx.palette, root: "g.graph" });
}

async function renderMarkmapDiagram(src, _jobTheme, ctx) {
  markmapPromise ||= import("./markmap-loader.js");
  const { renderMarkmap } = await markmapPromise;
  let svg;
  try {
    svg = await renderMarkmap(src, { notePath: ctx.notePath });
  } catch (e) {
    if (e && e.code === "empty") throw new Error(own(labels, "markmapEmpty") || e.message);
    throw e;
  }
  // node text lives in <foreignObject> (inline HTML made by markdown-it with raw HTML off): allowed here only
  return DOMPurify.sanitize(svg, {
    USE_PROFILES: { svg: true, svgFilters: true, html: true },
    ALLOWED_URI_REGEXP: PURIFY_CONFIG.ALLOWED_URI_REGEXP, // links to notes use the note62: scheme
    ADD_TAGS: ["foreignObject"],
    HTML_INTEGRATION_POINTS: { foreignobject: true },
    FORBID_TAGS: ["script", "iframe", "object", "embed", "form", "input", "button", "img", "video", "audio"],
  });
}

const RENDERERS = {
  mermaid: renderMermaid,
  plantuml: renderPlantUML,
  graphviz: renderGraphviz,
  markmap: renderMarkmapDiagram,
};

/** The diagram source: kept as text of the placeholder (attributes cannot carry "-->" through DOMPurify). */
export function sourceOf(el) {
  if (el._src !== undefined) return el._src;
  const code = el.querySelector(".diagram-pending code");
  return code ? code.textContent : "";
}

function apply(el, hash, entry, jobTheme) {
  if (el.dataset.hash !== hash) return;
  if (jobTheme && el.dataset.theme !== jobTheme) return; // the theme changed meanwhile, a newer render is queued
  const body = el.querySelector(":scope > .diagram-body") || el;
  body.innerHTML = entry.error ? errorHTML(entry.error) : entry.html;
  el.dataset.done = hash;
  el.classList.toggle("has-error", !!entry.error);
}

/** Applies a finished result to every placeholder with that hash (morphdom may have moved them). */
function applyAll(root, hash, entry, onChange, jobTheme) {
  // compare instead of building a selector: data-hash comes from sanitised user HTML
  for (const el of root.querySelectorAll(".diagram[data-hash]")) {
    if (el.dataset.hash !== hash) continue;
    onChange ? onChange(() => apply(el, hash, entry, jobTheme)) : apply(el, hash, entry, jobTheme);
  }
}

/** Diagram placeholders under `root`, or only under the given top-level `scopes` (nodes just inserted). */
function placeholders(root, scopes) {
  if (!scopes) return root.querySelectorAll(".diagram[data-hash]");
  const found = [];
  for (const node of scopes) {
    if (node.nodeType !== 1) continue;
    if (node.matches(".diagram[data-hash]")) found.push(node);
    for (const el of node.querySelectorAll(".diagram[data-hash]")) found.push(el);
  }
  return found;
}

/**
 * Renders every diagram placeholder under `root` that is not up to date (with `scopes`: only those below
 * the given nodes, so typing in a long note does not scan the whole document). Returns when all are done.
 */
export function hydrateDiagrams(root, onChange, scopes = null) {
  const jobs = [];
  const syncApplies = [];
  for (const el of placeholders(root, scopes)) {
    const hash = el.dataset.hash;
    if (!HASH.test(hash)) continue; // not produced by the renderer (forged attribute): never rendered
    if (el.dataset.done === hash && el.dataset.theme === theme) continue;
    const kind = el.dataset.kind;
    const jobTheme = theme; // captured now: the queue runs later, possibly after a theme switch
    // captured now too: the colour belongs to the cache key's theme, not to whatever is current when the job runs
    const text = themeText();
    const ctx = { text, palette: { text, background: themeBackground() }, notePath: el.dataset.note || "" };
    const key = `${jobTheme}:${hash}`;
    el.dataset.theme = jobTheme;
    const hit = cache.get(key);
    if (el._src === undefined) el._src = sourceOf(el);
    if (hit) {
      stats.cacheHits++;
      syncApplies.push(() => apply(el, hash, hit, jobTheme));
      continue;
    }
    if (inflight.has(key)) continue;
    inflight.add(key);
    const src = sourceOf(el);
    // keep the source on the element: the first render replaces the placeholder text, and a later
    // re-render (theme change) needs it again
    el._src = src;
    pendingCount++;
    const run = async () => {
      const t0 = performance.now();
      let entry;
      try {
        const render = own(RENDERERS, kind);
        if (!render) throw new Error(`Unknown diagram kind: ${kind}`);
        const html = await render(src, jobTheme, ctx);
        entry = { html };
      } catch (e) {
        stats.errors++;
        entry = { error: (e && e.message) || String(e) };
      }
      stats.rendered++;
      stats.lastMs[kind] = performance.now() - t0;
      stats.samples.push([kind, Math.round(stats.lastMs[kind])]);
      remember(key, entry);
      applyAll(root, hash, entry, onChange, jobTheme);
    };
    // one failing job must never block the queue: errors are contained per job
    const job = queue.then(run).catch((e) => {
      stats.errors++;
      console.error("diagram job failed:", e);
    }).finally(() => {
      inflight.delete(key);
      if (--pendingCount === 0) {
        const w = idleWaiters;
        idleWaiters = [];
        w.forEach((r) => r());
      }
    });
    queue = job;
    jobs.push(job);
  }
  // all cache hits in one go: one scroll-anchor correction, one layout
  if (syncApplies.length) {
    const run = () => syncApplies.forEach((f) => f());
    onChange ? onChange(run) : run();
  }
  return Promise.all(jobs);
}
