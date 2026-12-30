// What the Share extension takes from a page in Safari (docs/10, #1560). It runs inside the page before the window of
// the extension opens. The page is hostile input: only text, Markdown made here and web addresses leave it.

import { Readability, isProbablyReaderable } from "@mozilla/readability";
import TurndownService from "turndown";

/** An extension has about 120 MB of memory, so a huge page gives only its link. */
export const LIMITS = { elements: 50000, markdownBytes: 1024 * 1024, preview: 2000, selection: 20000, title: 300, attribute: 4000 };

// Note62 runs or draws some code blocks (views, diagrams): only languages of plain code keep their name.
const LANGUAGES = new Set(
  (
    "bash c clojure cpp csharp css dart diff elixir erlang go groovy haskell html ini java javascript js json jsx " +
    "kotlin less lua makefile markdown nginx objectivec perl php powershell python r ruby rust scala scss sh shell " +
    "sql swift toml ts tsx typescript xml yaml zsh"
  ).split(" "),
);

/** `value` as an `http(s)` address, else `null`. */
function webAddress(value, base) {
  if (!value) return null;
  try {
    const url = new URL(value, base);
    if (url.protocol !== "http:" && url.protocol !== "https:") return null;
    return url.href;
  } catch {
    return null;
  }
}

/** `address` in a Markdown link: what an address may hold and Markdown or Note62 would read as a mark is escaped. */
function destination(address) {
  return address
    .replace(/\(/g, "%28")
    .replace(/\)/g, "%29")
    .replace(/[\\`$|[\]]|&(?=#?\w+;)|%(?=%)|(?<=%)%|=(?==)|(?<==)=/g, "\\$&");
}

// The time of these three grows with the text, not with its square as `/\s*\n\s*/`, `/\s+$/` or a spread would.

/** `text` on one line. */
function oneLine(text) {
  return text.split("\n").map((line) => line.trim()).filter(Boolean).join(" ");
}

/** A run of backticks longer than any in `text`. */
function fence(text, shortest) {
  let longest = shortest - 1;
  for (const [run] of text.matchAll(/`+/g)) longest = Math.max(longest, run.length);
  return "`".repeat(longest + 1);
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
  const left = new Map(); // by part of the table: its rows from the current one on, a cell reaches no further
  for (const { parentNode } of table.rows) left.set(parentNode, (left.get(parentNode) ?? 0) + 1);
  const covered = []; // by column: how many of the next rows a cell above reaches into
  const rows = [];
  let size = 0;
  for (const row of table.rows) {
    const line = [];
    const below = [];
    const rest = left.get(row.parentNode);
    left.set(row.parentNode, rest - 1);
    for (const cell of row.cells) {
      while (covered[line.length] > 0) line.push(null);
      const width = span(cell, "colspan");
      // Zero is a span to the end of the part.
      const height = /^\s*0+\s*$/.test(cell.getAttribute("rowspan")) ? rest : Math.min(rest, span(cell, "rowspan"));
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

/**
 * `text` with a backslash before every pipe that would end a table cell. The table parser of Note62 keeps a pipe inside
 * a code span of single backticks, where a backslash would be shown, so this reads the backticks the way it does.
 */
function escapePipes(text) {
  let result = "";
  let code = false;
  let long = 0;
  let escaped = false;
  for (const [token] of text.matchAll(/`+|\\|\||[^`\\|]+/g)) {
    if (token === "|" && !code && !escaped) result += "\\";
    if (token.length > 1 && token[0] === "`") {
      if (!code) long = long === 0 ? token.length : long === token.length ? 0 : long;
    } else if (token === "`" && (code || (!escaped && long === 0))) {
      code = !code;
    }
    escaped = token === "\\";
    result += token;
  }
  return result;
}

function converter(base) {
  const service = new TurndownService({
    headingStyle: "atx",
    hr: "***", // `---` at the beginning would open frontmatter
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
      .replace(/(?<!\\)=(?==|$)|(?<==)=|^=/g, "\\=")
      .replace(/(^|\s)\^/g, "$1\\^")
      .replace(/(?<!\\)~(?=~|$)|(?<=~)~|^~/g, "\\~")
      .replace(/\|/g, "\\|")
      .replace(/^(\d+)\)/, "$1\\)")
      .replace(/^\+$/, "\\+")
      .replace(/(?<!\\)[!^]$/, "\\$&");

  service.remove([
    "script", "style", "noscript", "template", "iframe", "frame", "object", "embed", "form", "input", "button",
    "select", "textarea", "svg", "canvas", "video", "audio",
  ]);

  service.addRule("link", {
    filter: "a",
    replacement: (content, node) => {
      const href = webAddress(node.getAttribute("href"), base);
      const text = oneLine(content);
      // The mark of a heading that links to itself.
      if (/^(\\?#|¶|§)?$/.test(text) && node.closest("h1, h2, h3, h4, h5, h6")) return "";
      return href && text ? `[${text}](${destination(href)})` : content;
    },
  });

  service.addRule("picture", {
    filter: "img",
    replacement: (_, node) => {
      const source = webAddress(node.getAttribute("src"), base) ?? largest(node.getAttribute("srcset"), base);
      const isPixel = ["width", "height"].some((side) => Number(node.getAttribute(side) || 100) <= 2);
      if (!source || isPixel) return "";
      const alt = (node.getAttribute("alt") || "").replace(/\s+/g, " ").trim();
      return `![${service.escape(alt)}](${destination(source)})`;
    },
  });

  service.addRule("heading", {
    filter: ["h1", "h2", "h3", "h4", "h5", "h6"],
    replacement: (content, node) => `\n\n${"#".repeat(Number(node.nodeName[1]))} ${oneLine(content)}\n\n`,
  });

  // `prepare` made its content one text and its class the language.
  service.addRule("code", {
    filter: "pre",
    replacement: (_, node) => {
      const code = node.textContent.replace(/\n$/, "");
      const marks = fence(code, 3);
      return `\n\n${marks}${node.getAttribute("class") ?? ""}\n${code}\n${marks}\n\n`;
    },
  });

  service.addRule("inlineCode", {
    filter: "code",
    replacement: (_, node) => {
      const code = node.textContent.replace(/[\r\n]+/g, " ");
      if (!code.trim()) return code;
      const marks = fence(code, 1);
      const space = /^[` ]|[` ]$/.test(code) ? " " : "";
      return marks + space + code + space + marks;
    },
  });

  // Own tables: the usual plugin keeps a table it cannot write as HTML.
  service.addRule("table", {
    filter: "table",
    replacement: (content, node) => {
      const rows = grid(node) ?? [];
      const columns = Math.max(0, ...rows.map((row) => row.length));
      const isLayout =
        rows.length < 2 ||
        columns < 2 ||
        node.querySelector("table, pre, blockquote, h1, h2, h3, h4, h5, h6") ||
        (node.querySelector("ul, ol") && !node.querySelector("th"));
      if (isLayout) return `\n\n${content}\n\n`;
      const cell = (element) =>
        element === null ? "" : escapePipes(oneLine(convert(element)));
      const line = (row) => `| ${row.map(cell).join(" | ")} |`;
      const lines = rows.map(line);
      // Only the first row says how many columns there are; filling up the others could multiply the page.
      lines[0] += " |".repeat(columns - rows[0].length);
      lines.splice(1, 0, `|${" --- |".repeat(columns)}`);
      const caption = node.caption ? `${convert(node.caption)}\n\n` : "";
      return `\n\n${caption}${lines.join("\n")}\n\n`;
    },
  });

  // Turndown trims its result with an expression that is slow on long runs of spaces, so the result is taken from a
  // box around the content before that.
  let result = "";
  service.addRule("box", {
    filter: (node) => node.parentNode !== null && node.parentNode.parentNode === null,
    replacement: (content) => {
      result = content;
      return "";
    },
  });
  function convert(element) {
    const root = element.ownerDocument.createElement("div");
    const box = root.appendChild(element.ownerDocument.createElement("div"));
    const copy = element.cloneNode(true);
    while (copy.firstChild) box.append(copy.firstChild);
    result = "";
    service.turndown(root);
    return result.trim();
  }
  return convert;
}

/** Long attributes of pictures and of the page's data, which Readability would search for a long time, are cut. */
function shorten(document) {
  for (const element of document.querySelectorAll("[srcset], img, source, meta")) {
    for (const { name, value } of Array.from(element.attributes)) {
      if (value.length <= LIMITS.attribute || name === "content") continue;
      const short = name === "alt" ? value.slice(0, LIMITS.attribute) : name === "srcset" && largest(value, document.baseURI);
      if (short && short.length <= LIMITS.attribute) element.setAttribute(name, short);
      else element.removeAttribute(name);
    }
  }
}

/** Makes the article ready for Markdown: code is one text with a known language, a list starts with a whole number. */
function prepare(element) {
  for (const pre of element.querySelectorAll("pre")) {
    const classes = `${pre.querySelector("code")?.getAttribute("class") ?? ""} ${pre.getAttribute("class") ?? ""}`;
    const named = /(?:^|\s)(?:language|lang)-([\w+#-]+)/.exec(classes)?.[1].toLowerCase();
    for (const line of pre.querySelectorAll("br")) line.replaceWith("\n");
    // Lines that are blocks have no new line between them in the text.
    for (const { nextSibling, lastChild } of pre.querySelectorAll("div, p, li, tr")) {
      if (nextSibling && !nextSibling.data?.startsWith("\n") && !lastChild?.data?.endsWith("\n")) nextSibling.before("\n");
    }
    // A lone carriage return is a new line in Markdown too: it would leave the list or the quote the code is in.
    pre.textContent = pre.textContent.replace(/\r\n?/g, "\n");
    pre.setAttribute("class", LANGUAGES.has(named) ? named : "");
  }
  for (const line of element.querySelectorAll("code br")) line.replaceWith("\n");
  for (const list of element.querySelectorAll("ol[start]")) {
    if (!/^\d{1,8}$/.test(list.getAttribute("start"))) list.removeAttribute("start");
  }
}

const BLOCKS = new Set(
  (
    "ADDRESS ARTICLE ASIDE BLOCKQUOTE BR CAPTION DD DIV DL DT FIGCAPTION FIGURE FOOTER H1 H2 H3 H4 H5 H6 HEADER HR LI " +
    "MAIN OL P PRE SECTION TABLE TR UL"
  ).split(" "),
);

/** The beginning of the text of `element`, every text once and every block on its own line. */
function plainPreview(element) {
  let text = "";
  let line = "";
  const endLine = () => {
    const words = line.replace(/\s+/g, " ").trim();
    if (words) text += (text && "\n") + words;
    line = "";
  };
  let node = element.firstChild;
  while (node && text.length < LIMITS.preview) {
    if (node.nodeType === 3) line += node.data;
    if (BLOCKS.has(node.nodeName)) endLine();
    else if (node.nodeName === "TD" || node.nodeName === "TH") line += " ";
    if (node.firstChild) {
      node = node.firstChild;
      continue;
    }
    while (node !== element && !node.nextSibling) {
      node = node.parentNode;
      if (BLOCKS.has(node.nodeName)) endLine();
    }
    node = node === element ? null : node.nextSibling;
  }
  endLine();
  return text.slice(0, LIMITS.preview);
}

/** The article of `document` as `{title, markdown, preview}`, or `null` when it has none that fits the limits. */
function readArticle(document) {
  if (document.getElementsByTagName("*").length > LIMITS.elements) return null;
  if (!isProbablyReaderable(document)) return null;
  // Readability changes what it reads, so it gets a copy. A copy has no window: nothing in it loads or runs.
  const copy = document.cloneNode(true);
  shorten(copy);
  const found = new Readability(copy, { serializer: (element) => element, keepClasses: true }).parse();
  if (!found?.content) return null;
  prepare(found.content);
  const markdown = converter(document.baseURI)(found.content);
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
