// Small pure helpers shared by the plugins, the browser app and the tests.

/**
 * Own-property lookup for tables whose keys come from user text (`[[constructor]]`, `[!__proto__]`,
 * `view: toString`): a plain `obj[key]` would find inherited members of Object.prototype.
 */
export function own(table, key) {
  return table !== null && typeof table === "object" && Object.hasOwn(table, key) ? table[key] : undefined;
}

/** Local calendar date as YYYY-MM-DD (not toISOString, which is UTC and shifts around midnight). */
export function localISODate(date = new Date()) {
  const p = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${p(date.getMonth() + 1)}-${p(date.getDate())}`;
}

/** Heading slug. Keeps Unicode letters (Czech diacritics), no percent-encoding. */
export function slugify(text) {
  return String(text)
    .normalize("NFC")
    .trim()
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\s_-]/gu, "")
    .replace(/\s+/g, "-");
}

/** URL of a vault file in the custom scheme. */
export function vaultURL(path) {
  return "note62://vault/" + path.split("/").map(encodeURIComponent).join("/");
}

/**
 * Resolves a relative link from a note against its folder.
 * Returns a vault-relative path or null when it leaves the vault.
 */
export function resolveRelative(notePath, href) {
  let target;
  try {
    target = decodeURIComponent(href);
  } catch {
    return null;
  }
  const parts = target.startsWith("/") ? [] : (notePath || "").split("/").slice(0, -1);
  for (const seg of target.split("/")) {
    if (seg === "" || seg === ".") continue;
    if (seg === "..") {
      if (parts.length === 0) return null;
      parts.pop();
    } else {
      parts.push(seg);
    }
  }
  return parts.join("/");
}

/** cyrb53 string hash (fast, non-cryptographic) used as the diagram cache key. */
export function hashString(str, seed = 0) {
  let h1 = 0xdeadbeef ^ seed;
  let h2 = 0x41c6ce57 ^ seed;
  for (let i = 0; i < str.length; i++) {
    const ch = str.charCodeAt(i);
    h1 = Math.imul(h1 ^ ch, 2654435761);
    h2 = Math.imul(h2 ^ ch, 1597334677);
  }
  h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507) ^ Math.imul(h2 ^ (h2 >>> 13), 3266489909);
  h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507) ^ Math.imul(h1 ^ (h1 >>> 13), 3266489909);
  return (4294967296 * (2097151 & h2) + (h1 >>> 0)).toString(36) + "-" + str.length.toString(36);
}

const IMAGE_EXT = new Set(["png", "jpg", "jpeg", "gif", "svg", "webp", "avif", "heic", "bmp"]);

export function extensionOf(path) {
  const m = /\.([A-Za-z0-9]+)$/.exec(path);
  return m ? m[1].toLowerCase() : "";
}

export function isImagePath(path) {
  return IMAGE_EXT.has(extensionOf(path));
}

/** Splits `[[target#fragment|alias]]` content (already without the brackets). */
export function parseWikilink(raw) {
  // `\|` appears when the link sits inside a table cell
  const m = /^((?:[^|\\]|\\(?!\|))*)(?:\\?\|(.*))?$/s.exec(raw);
  const head = m ? m[1] : raw;
  const alias = m && m[2] !== undefined ? m[2].trim() : null;
  const hash = head.indexOf("#");
  const target = (hash < 0 ? head : head.slice(0, hash)).trim();
  const fragment = hash < 0 ? "" : head.slice(hash + 1).trim();
  return { target, fragment, alias };
}

const NO_FRONTMATTER = { lines: 0, end: 0, inner: "" };

/**
 * Frontmatter at the start of an already normalised text (LF only, no BOM): `lines` is the number of
 * leading lines it takes (0 when there is none), `end` the offset right after its closing line and
 * that line's newline, `inner` the text between the delimiters. The scan stops at the closing
 * delimiter, so a long note is not split into lines on every keystroke.
 */
export function frontmatterSpan(src) {
  if (!src.startsWith("---\n")) return NO_FRONTMATTER;
  const innerStart = 4;
  let lines = 1;
  let lineStart = innerStart;
  for (;;) {
    const nl = src.indexOf("\n", lineStart);
    const line = src.slice(lineStart, nl < 0 ? src.length : nl);
    lines++;
    if (line === "---" || line === "...") {
      return { lines, end: nl < 0 ? src.length : nl + 1, inner: lineStart > innerStart ? src.slice(innerStart, lineStart - 1) : "" };
    }
    if (nl < 0) return NO_FRONTMATTER;
    lineStart = nl + 1;
  }
}

/** Number of leading lines taken by a valid frontmatter block (0 when none). */
export function frontmatterLength(text) {
  return frontmatterSpan(text.replace(/^﻿/, "").replace(/\r\n?/g, "\n")).lines;
}

/**
 * Validates the source of a PDF frame. The placeholder comes from sanitised user HTML, so its data
 * attributes cannot be trusted: only a `.pdf` file inside note62://vault/ is accepted, never a
 * traversal and never another file type (an HTML or SVG document in a frame would run script).
 */
export function safePdfURL(src, page) {
  const m = /^note62:\/\/vault\/((?:[^/?#\\]+\/)*[^/?#\\]+\.pdf)$/i.exec(String(src || ""));
  if (!m) return null;
  for (const seg of m[1].split("/")) {
    let d;
    try {
      d = decodeURIComponent(seg);
    } catch {
      return null;
    }
    if (d === "." || d === ".." || d.includes("/") || d.includes("\\") || d.includes("\0")) return null;
  }
  return String(src) + (/^\d{1,5}$/.test(page || "") ? `#page=${page}` : "");
}
