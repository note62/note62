// What the Share extension takes from a page in Safari (docs/10, #1560). It runs inside the page before the window of
// the extension opens. The page is hostile input: only text, Markdown made here and web addresses leave it.

import { Readability, isProbablyReaderable } from "@mozilla/readability";
import TurndownService from "turndown";

/** An extension has about 120 MB of memory, so a huge page gives only its link. */
export const LIMITS = { elements: 50000, markdownBytes: 1024 * 1024, preview: 2000, selection: 20000, title: 300 };

// Note62 runs or draws some code blocks (views, diagrams): only languages of plain code keep their name.
const LANGUAGES = new Set(
  (
    "bash c clojure cpp csharp css dart diff elixir erlang go groovy haskell html ini java javascript js json jsx " +
    "kotlin less lua makefile markdown nginx objectivec perl php powershell python r ruby rust scala scss sh shell " +
    "sql swift toml ts tsx typescript xml yaml zsh"
  ).split(" "),
);

/** `value` as an `http(s)` address that can stand in a Markdown link, else `null`. */
function webAddress(value, base) {
  if (!value) return null;
  try {
    const url = new URL(value, base);
    if (url.protocol !== "http:" && url.protocol !== "https:") return null;
    return url.href.replace(/\(/g, "%28").replace(/\)/g, "%29");
  } catch {
    return null;
  }
}

/** The biggest picture of a `srcset` by its width or density. Read word by word: a page can make it very long. */
export function largest(srcset, base) {
  let best = null;
  let address = null;
  const take = (size) => {
    const url = address && webAddress(address, base);
    if (url && (!best || size > best.size)) best = { url, size };
    address = null;
  };
  for (const word of (srcset ?? "").slice(0, 20000).split(/\s+/)) {
    const size = address && /^([\d.]+)[xw](?:,|$)/.exec(word);
    if (size) take(Number(size[1]));
    else take(1);
    const rest = (size ? word.slice(size[0].length) : word).replace(/^,+/, "");
    if (!rest) continue;
    address = rest;
    if (rest.endsWith(",")) {
      address = rest.slice(0, -1);
      take(1);
    }
  }
  take(1);
  return best?.url ?? null;
}

/**
 * The cells of `table` in their columns: a place covered by a spanning cell is `null`. `null` for a table whose spans
 * would make it many times bigger than what the page holds.
 */
function grid(table) {
  const span = (cell, name) => Math.max(1, Math.min(1000, Number(cell.getAttribute(name)) || 1));
  const covered = []; // by column: how many of the next rows a cell above reaches into
  const rows = [];
  let size = 0;
  for (const row of table.rows) {
    const line = [];
    const below = [];
    for (const cell of row.cells) {
      while (covered[line.length] > 0) line.push(null);
      const width = span(cell, "colspan");
      const height = span(cell, "rowspan");
      for (let i = 0; i < width; i++) {
        if (height > 1) below.push([line.length, height]);
        line.push(i === 0 ? cell : null);
      }
      if (size + line.length > LIMITS.elements) return null;
    }
    size += Math.max(line.length, covered.length);
    if (size > LIMITS.elements) return null;
    for (let i = 0; i < covered.length; i++) if (covered[i] > 0) covered[i]--;
    for (const [column, height] of below) covered[column] = height - 1;
    rows.push(line);
  }
  return rows;
}

function converter(base) {
  const service = new TurndownService({
    headingStyle: "atx",
    hr: "---",
    bulletListMarker: "-",
    codeBlockStyle: "fenced",
  });
  const escape = service.escape.bind(service);
  // On top of Markdown: no HTML, entity, tag, math, comment or highlight is made from the text of a page. A mark at
  // the edge of a text counts too: the next element may bring the rest of it (`%<b>%`, or `!` before a link).
  service.escape = (text) =>
    escape(text)
      .replace(/</g, "\\<")
      .replace(/&(?=#?\w*(;|$))/g, "\\&")
      .replace(/(?<![\p{L}\p{N}_\\])#(?=[^\s#]|$)/gu, "\\#")
      .replace(/\$/g, "\\$")
      .replace(/%(?=%|$)|(?<=%)%|^%/g, "\\%")
      .replace(/=(?==|$)|(?<==)=|(?<!\\)^=/g, "\\=")
      .replace(/(^|\s)\^/g, "$1\\^")
      .replace(/(?<!\\)[!^]$/, "\\$&");

  service.remove([
    "script", "style", "noscript", "template", "iframe", "frame", "object", "embed", "form", "input", "button",
    "select", "textarea", "svg", "canvas", "video", "audio",
  ]);

  service.addRule("link", {
    filter: "a",
    replacement: (content, node) => {
      const href = webAddress(node.getAttribute("href"), base);
      const text = content.trim().replace(/\s*\n\s*/g, " ");
      return href && text ? `[${text}](${href})` : content;
    },
  });

  service.addRule("picture", {
    filter: "img",
    replacement: (_, node) => {
      const source = webAddress(node.getAttribute("src"), base) ?? largest(node.getAttribute("srcset"), base);
      const isPixel = ["width", "height"].some((side) => Number(node.getAttribute(side) || 100) <= 2);
      if (!source || isPixel) return "";
      const alt = (node.getAttribute("alt") || "").replace(/\s+/g, " ").trim();
      return `![${service.escape(alt)}](${source})`;
    },
  });

  service.addRule("code", {
    filter: "pre",
    replacement: (_, node) => {
      for (const line of node.querySelectorAll("br")) line.replaceWith("\n");
      const code = node.textContent.replace(/\n$/, "");
      const classes = `${node.querySelector("code")?.getAttribute("class") ?? ""} ${node.getAttribute("class") ?? ""}`;
      const named = /(?:^|\s)(?:language|lang)-([\w+#-]+)/.exec(classes)?.[1].toLowerCase();
      const longest = Math.max(2, ...(code.match(/`+/g) ?? []).map((run) => run.length));
      const fence = "`".repeat(longest + 1);
      return `\n\n${fence}${LANGUAGES.has(named) ? named : ""}\n${code}\n${fence}\n\n`;
    },
  });

  // Own tables: the usual plugin keeps a table it cannot write as HTML.
  service.addRule("table", {
    filter: "table",
    replacement: (content, node) => {
      const rows = grid(node) ?? [];
      const columns = Math.max(0, ...rows.map((row) => row.length));
      const isLayout =
        rows.length < 2 || columns < 2 || node.querySelector("table, pre, ul, ol, blockquote, h1, h2, h3, h4, h5, h6");
      if (isLayout) return `\n\n${content}\n\n`;
      const cell = (element) =>
        element === null ? "" : service.turndown(element).replace(/\s*\n\s*/g, " ").replace(/\|/g, "\\|");
      const line = (row) => `| ${row.map(cell).join(" | ")} |`;
      const lines = rows.map(line);
      // Only the first row says how many columns there are; filling up the others could multiply the page.
      lines[0] += " |".repeat(columns - rows[0].length);
      lines.splice(1, 0, `|${" --- |".repeat(columns)}`);
      const caption = node.caption ? `${service.turndown(node.caption)}\n\n` : "";
      return `\n\n${caption}${lines.join("\n")}\n\n`;
    },
  });
  return service;
}

function plainPreview(element) {
  const blocks = Array.from(element.querySelectorAll("p, li, h1, h2, h3, h4, h5, h6, pre"), (block) =>
    block.textContent.replace(/\s+/g, " ").trim(),
  ).filter(Boolean);
  const text = blocks.length ? blocks.join("\n") : element.textContent.replace(/\s+/g, " ").trim();
  return text.slice(0, LIMITS.preview);
}

/** The article of `document` as `{title, markdown, preview}`, or `null` when it has none that fits the limits. */
function readArticle(document) {
  if (document.getElementsByTagName("*").length > LIMITS.elements) return null;
  if (!isProbablyReaderable(document)) return null;
  // Readability changes what it reads, so it gets a copy. A copy has no window: nothing in it loads or runs.
  const found = new Readability(document.cloneNode(true), { serializer: (element) => element, keepClasses: true })
    .parse();
  if (!found?.content) return null;
  const markdown = converter(document.baseURI).turndown(found.content).trim();
  if (!markdown || new TextEncoder().encode(markdown).length > LIMITS.markdownBytes) return null;
  return { title: found.title, markdown, preview: plainPreview(found.content) };
}

/** The record of a page: `url`, `title`, `selection` and, for an article, `markdown` and `preview`. */
export function readPage(document, window) {
  const result = { url: document.URL, title: document.title };
  const selection = String(window.getSelection?.() ?? "").trim();
  if (selection) result.selection = selection.slice(0, LIMITS.selection);
  try {
    const article = readArticle(document);
    if (article) {
      result.title = article.title || result.title;
      result.markdown = article.markdown;
      result.preview = article.preview;
    }
  } catch {
    // A page that cannot be read gives its link.
  }
  result.title = (result.title || "").replace(/\s+/g, " ").trim().slice(0, LIMITS.title);
  return result;
}
