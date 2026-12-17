// Where a point or a selection of the preview is in the source (docs/04, "Výběr a vstup do editace"). The page only
// measures: the host receives source lines and, for a click, the word under the pointer, and decides what to do.
// Every block carries `data-line` (first source line, 0-based) and `data-line-end` (exclusive); lines inside a block
// (a paragraph of several lines, a code block) are counted from the line breaks the renderer wrote.

import { sourceLine } from "./context-menu.js";

/** Content that is not the source of this note (an embedded note, the result of a ```tasks or ```view block). */
const FOREIGN = ".transclusion, .tasks-view, .view-block";

const WORD = /[\p{L}\p{N}_]+/gu;

/**
 * What the page makes up and the source does not have: the number of a footnote and its way back, the name of a callout
 * type shown as its title (`data-generated`), the chips of a task (its date, priority, repeat), the table of contents, a formula. Its text is not counted as words of a line.
 */
const GENERATED = "[data-generated], .footnote-ref, .footnote-backref, .table-of-contents, .katex, .chip";

/** A longer word is not sent: the host refuses it (`BridgeMessage.maxWordLength`, UTF-16 units), the click then goes to the line only. */
export const MAX_WORD = 200;

/** A fenced code block starts with its fence line, an indented one (also a `<pre>`) with its first line of code. */
function isFenced(el) {
  return el.tagName === "PRE" && el.hasAttribute("data-fence");
}

/** ⌥-click, the gesture that takes the reader into the editor: no other click handler of the page acts on it. */
export function isEditClick(event) {
  return event.altKey && !event.metaKey && !event.ctrlKey && !event.shiftKey;
}

/**
 * The element of this note's source that `node` belongs to: the nearest ancestor with a valid `data-line`, where the
 * lines of an embedded note or of a view are not lines of this note (the block that shows them is).
 */
export function lineElement(node) {
  let el = node instanceof Element ? node : node && node.parentElement;
  el = el ? el.closest("[data-line]") : null;
  while (el) {
    const foreign = el.closest(FOREIGN);
    if (!foreign) return sourceLine(el) !== null ? el : parentLine(el);
    if (sourceLine(foreign) !== null && foreign.hasAttribute("data-line")) return foreign;
    el = foreign.parentElement ? foreign.parentElement.closest("[data-line]") : null;
  }
  return null;
}

function parentLine(el) {
  return el.parentElement ? lineElement(el.parentElement) : null;
}

/** The last source line of a block (the end of `data-line-end`, which is exclusive). */
export function lastLine(el) {
  const first = sourceLine(el);
  const end = Number(el.dataset.lineEnd);
  return Number.isInteger(end) && end - 1 > first ? end - 1 : first;
}

/**
 * The text of a block as the lines of the source show it, `\n` between two lines, without the content of the blocks
 * inside it (a nested list, an embedded note): `{ text, caret }` where `caret` is where the point (`node`, `offset`)
 * falls in `text` (the end when it is not inside the block).
 */
function flatten(el, node, offset) {
  const code = el.tagName === "PRE";
  const walker = el.ownerDocument.createTreeWalker(el, 0x1 | 0x4, {
    acceptNode(n) {
      if (n === el) return 3; // FILTER_SKIP: look inside
      if (n.nodeType === 3) return 1;
      if (n.hasAttribute("data-nl")) return 1; // where the text goes on a later source line (`linemarks.js`)
      if (n.hasAttribute("data-line") || n.matches(FOREIGN) || n.matches(GENERATED)) return 2; // FILTER_REJECT
      return 3;
    },
  });
  // a caret between the children of an element: it is where the first node at or after it starts
  const probe = node instanceof Element ? el.ownerDocument.createRange() : null;
  if (probe) probe.setStart(node, offset);
  let text = "";
  let caret = -1;
  // where a source line begins: the index in `text` after the line break, and the lines since the first one
  const breaks = [];
  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
    if (probe && caret < 0 && probe.comparePoint(n, 0) >= 0) caret = text.length;
    if (n.nodeType === 1) {
      const rel = Number(n.getAttribute("data-nl")) || 0;
      // two marks for the same line in a row are one
      if (breaks.length > 0 && breaks[breaks.length - 1].rel === rel) continue;
      text += "\n";
      breaks.push({ at: text.length, rel });
      continue;
    }
    // The lines of a paragraph are told by the marks the renderer wrote, not by the line breaks it drew (a comment takes
    // its own away); only in a block of code every line break is a line of the source.
    let data = n.data;
    if (code) {
      let seen = breaks.length;
      for (let k = data.indexOf("\n"); k >= 0; k = data.indexOf("\n", k + 1)) {
        breaks.push({ at: text.length + k + 1, rel: ++seen });
      }
    } else data = data.replace(/\n/g, " ");
    if (n === node) caret = text.length + Math.max(0, Math.min(offset, data.length));
    text += data;
  }
  return { text, caret: caret < 0 ? text.length : caret, breaks };
}

/**
 * The text of each source line an element shows text on, as `[{ line, text }]` in order. The one place where the text of
 * a line is put together from what the page has: `locate` and `visibleWords` both use it.
 */
function lineTexts(el, flat = flatten(el, null, 0)) {
  const first = sourceLine(el);
  const base = isFenced(el) ? first + 1 : first;
  const out = [];
  let from = 0;
  let rel = 0;
  for (const b of flat.breaks) {
    out.push({ line: base + rel, text: flat.text.slice(from, b.at - 1) });
    from = b.at;
    rel = b.rel;
  }
  out.push({ line: base + rel, text: flat.text.slice(from) });
  return out;
}

/**
 * The words of the source line `line` that come before the element `el` in the page. A line can be shown by several
 * elements that all start on it (the cells of a table row each have the line of the row): the text of the line is all
 * of them in the order of the page, so the words of the ones before `el` count in the occurrence of a word of `el`.
 */
function wordsBefore(el, line) {
  const root = el.getRootNode();
  if (!root.querySelectorAll) return [];
  const words = [];
  for (const other of root.querySelectorAll(`[data-line="${sourceLine(el)}"]`)) {
    if (other === el) break;
    if (lineElement(other) !== other) continue;
    for (const piece of lineTexts(other)) if (piece.line === line) words.push(...(piece.text.match(WORD) || []));
  }
  return words;
}

/**
 * The spot of a caret in the source: `{ line, word, occurrence, offset }`. `line` is the 0-based source line;
 * `word` is the word the caret touches, `occurrence` how many times the same word comes before it on that line and
 * `offset` how far into the word the caret is, so that the host can put the cursor of the editor to the same
 * place (word is null for a caret between words). Null when the caret is in no block of the source.
 */
function locate(node, offset) {
  const el = lineElement(node);
  if (!el) return null;
  const first = sourceLine(el);
  const { text, caret, breaks } = flatten(el, node, offset);
  // a fenced code block starts with its fence line
  const base = isFenced(el) ? first + 1 : first;
  const before = text.slice(0, caret);
  // the lines since the first one at the last line break before the caret
  let rel = 0;
  for (const b of breaks) if (b.at <= caret) rel = b.rel;
  const rawLine = base + rel;
  const last = Math.max(lastLine(el), first);
  const line = Math.min(rawLine, last);
  const start = before.lastIndexOf("\n") + 1;
  const endBreak = text.indexOf("\n", caret);
  const segment = text.slice(start, endBreak < 0 ? text.length : endBreak);
  const at = caret - start;
  // `atLineStart`: the caret is at the very beginning of its source line; `atBlockStart`: of the text of its block
  const out = { line, word: null, occurrence: 0, offset: 0, rawLine, last, atLineStart: caret === start, atBlockStart: caret === 0, el };
  const words = [...segment.matchAll(WORD)];
  const hit = words.find((m) => at >= m.index && at <= m.index + m[0].length);
  if (hit && hit[0].length <= MAX_WORD) {
    out.word = hit[0];
    out.offset = at - hit.index;
    const earlier = [...wordsBefore(el, rawLine), ...words.filter((m) => m.index < hit.index).map((m) => m[0])];
    out.occurrence = earlier.filter((w) => w === hit[0]).length;
  }
  return out;
}

/**
 * Where a caret is in the source, as the parser put it on the page (`plugins/srcpos.js`): `{ line, column }`, the 0-based line and the
 * UTF-16 column in it. A run of text that is the source character for character gives the column of the caret in it, an atomic one
 * (an escape, an entity) its start or its end, and what the page makes up the start of its token. Null where the page has no position.
 */
export function sourcePosition(node, offset) {
  if (!node) return null;
  let holder;
  let inside = -1; // the caret in the text of a run of source text, or -1
  if (node.nodeType === 3) {
    holder = node.parentElement ? node.parentElement.closest("[data-sp]") : null;
    inside = offset;
  } else {
    const child = node.childNodes[offset] || null;
    holder = child && child.nodeType === 1 ? (child.matches("[data-sp]") ? child : child.querySelector("[data-sp]")) : null;
    if (!holder && child && child.nodeType === 3 && node.closest) holder = node.closest("[data-sp]");
    inside = 0;
  }
  const block = holder ? holder.closest("[data-line]") : null;
  if (!holder || !block || lineElement(holder) !== block) return null;
  const [rel, column] = holder.getAttribute("data-sp").split(":").map(Number);
  if (!Number.isInteger(rel) || !Number.isInteger(column)) return null;
  const line = sourceLine(block);
  if (line === null) return null;
  // a run of text of the source and nothing else in it: the caret is where it is in the text
  const run = holder.tagName === "SPAN" && !holder.hasAttribute("class") && holder.childElementCount === 0;
  let extra = 0;
  if (run && holder.hasAttribute("data-sl")) extra = inside > 0 ? Number(holder.getAttribute("data-sl")) : 0;
  else if (run) extra = Math.max(0, Math.min(inside, holder.textContent.length));
  return { line: line + rel, column: column + extra };
}

export function sourcePoint(node, offset) {
  const found = locate(node, offset);
  if (!found) return null;
  const { atLineStart, atBlockStart, rawLine, last, el, ...point } = found;
  return point;
}

/** The lines `{ lo, hi }` (`hi` exclusive) that all the blocks the range touches cover, in whatever order the page has them. */
function touchedSpan(range, root) {
  let lo = Infinity;
  let hi = -Infinity;
  for (const el of root.querySelectorAll("[data-line]")) {
    if (lineElement(el) !== el || !range.intersectsNode(el)) continue;
    lo = Math.min(lo, sourceLine(el));
    hi = Math.max(hi, lastLine(el) + 1);
  }
  return hi > lo ? { lo, hi } : null;
}

/**
 * The lines `{ lo, hi }` (`hi` exclusive) of the blocks that lie wholly inside the range, in whatever order the page has
 * them: the blocks between the two ends, which no end says anything about.
 */
function innerSpan(range, root) {
  let lo = Infinity;
  let hi = -Infinity;
  for (const el of root.querySelectorAll("[data-line]")) {
    if (lineElement(el) !== el) continue;
    if (range.comparePoint(el, 0) !== 0 || range.comparePoint(el, el.childNodes.length) !== 0) continue;
    lo = Math.min(lo, sourceLine(el));
    hi = Math.max(hi, lastLine(el) + 1);
  }
  return hi > lo ? { lo, hi } : null;
}

/** The block before `el` in the document, the one a selection that ends at the very start of `el` really ends in. */
function previousBlock(el) {
  let p = el;
  while (p && !p.previousElementSibling) p = p.parentElement;
  p = p ? p.previousElementSibling : null;
  if (!p) return null;
  const inner = [...p.querySelectorAll("[data-line]")].filter((e) => lineElement(e) === e);
  const found = inner.length ? inner[inner.length - 1] : p;
  return found.hasAttribute("data-line") && lineElement(found) === found ? found : null;
}

/**
 * The block of this note's source that a point inside generated content belongs to (the result of a ```tasks or
 * ```view block, an embedded note, a drawn diagram), or null for an ordinary point. Such content has no source lines
 * of its own: a selection that starts or ends in it covers the whole block, from `data-line` to `data-line-end`.
 */
export function generatedBlock(node) {
  const start = node instanceof Element ? node : node && node.parentElement;
  const generated = start ? start.closest(`${FOREIGN}, .diagram`) : null;
  if (!generated) return null;
  return generated.hasAttribute("data-line") && sourceLine(generated) !== null ? generated : parentLine(generated);
}

/** Does the text of `block` that lies on the `side` of the point of the range (`start`: after it, `end`: before it) hold anything? */
function hasContentBeside(block, range, side) {
  const probe = block.ownerDocument.createRange();
  if (side === "end") {
    probe.setStart(block, 0);
    probe.setEnd(range.endContainer, range.endOffset);
  } else {
    probe.setStart(range.startContainer, range.startOffset);
    probe.setEnd(block, block.childNodes.length);
  }
  return /\S/.test(probe.toString());
}

/**
 * The lines an end of the range covers, as `{ lo, hi }` with `hi` exclusive, or null when it is in no block. `role` says
 * which end it is. The end of a range is exclusive: a selection that stops at the very beginning of a line does not
 * cover that line, whatever the line is in (a block, between blocks, generated content). A line is cut to the lines of its
 * block only after that, so that the end of the text of a block is not taken for the line before it.
 */
function coverOfPoint(range, role, point) {
  const node = role === "start" ? range.startContainer : range.endContainer;
  // generated content has no lines of its own: a selection that really contains some of it covers the whole block
  const generated = generatedBlock(node);
  if (generated) {
    if (hasContentBeside(generated, range, role)) return { lo: sourceLine(generated), hi: lastLine(generated) + 1 };
    if (role === "start") return { lo: lastLine(generated) + 1, hi: lastLine(generated) + 1 };
    const prev = previousBlock(generated);
    const hi = prev ? lastLine(prev) + 1 : sourceLine(generated);
    return { lo: hi, hi };
  }
  if (!point) return null;
  if (role === "start") return { lo: point.line, hi: point.line + 1 };
  let hi = point.atLineStart ? point.rawLine : point.rawLine + 1;
  if (point.atLineStart && point.atBlockStart) {
    // the very beginning of a block: it ends in what comes before it (a fence line, the block before)
    const prev = isFenced(point.el) ? null : previousBlock(point.el);
    hi = isFenced(point.el) ? sourceLine(point.el) + 1 : prev ? lastLine(prev) + 1 : point.rawLine;
  }
  hi = Math.min(hi, point.last + 1);
  // the line the end is in is covered unless the end is at its very start
  return { lo: point.atLineStart ? hi : Math.min(point.rawLine, hi - 1), hi };
}

/**
 * The source lines `{ start, end }` (0-based, inclusive) a selection covers, or null for no selection or one outside
 * the note. The two ends and every block between them give lines of the source; the selection covers from the least to
 * the greatest of them, whatever their order in the page (the footnotes are moved to its end).
 */
export function selectionLines(selection, root) {
  if (!selection || selection.rangeCount === 0 || selection.isCollapsed) return null;
  const range = selection.getRangeAt(0);
  const common = range.commonAncestorContainer;
  if (!root.contains(common) && !common.contains(root)) return null;
  const from = locate(range.startContainer, range.startOffset);
  const to = locate(range.endContainer, range.endOffset);
  let covers = [coverOfPoint(range, "start", from), coverOfPoint(range, "end", to)];
  // an end that is in no block (the select-all of the page): the blocks the range touches
  if (covers.includes(null)) covers = [...covers.filter(Boolean), touchedSpan(range, root)].filter(Boolean);
  // and the blocks between the ends, which can be in any place of the source (the footnotes are drawn last)
  covers = [...covers, innerSpan(range, root)].filter(Boolean);
  if (covers.length === 0) return null;
  const start = Math.min(...covers.map((c) => c.lo));
  const end = Math.max(...covers.map((c) => c.hi)) - 1;
  return end < start ? null : { start, end };
}

/**
 * The words the page shows of each source line, as a map from the line to its words in order: what the editor has to
 * see in a line of the source as well (`VisibleLine`), checked against shared fixtures (`test/fixtures/visible-lines.json`).
 */
export function visibleWords(root) {
  const lines = new Map();
  for (const el of root.querySelectorAll("[data-line]")) {
    if (lineElement(el) !== el) continue;
    for (const { line, text } of lineTexts(el)) {
      lines.set(line, [...(lines.get(line) || []), ...(text.match(WORD) || [])]);
    }
  }
  return lines;
}
