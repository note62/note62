// The rendered document: markdown -> top-level blocks -> sanitised DOM nodes, updated incrementally.
//
// Rendering the whole note again on every keystroke costs time proportional to its size (docs/adr/0002).
// Here the note is kept as a list of top-level blocks, each with its source lines and its DOM nodes.
// An edit re-parses only a window of blocks around the changed lines:
//
//   1. the old and new text are compared (common prefix and suffix), which gives the changed lines;
//   2. the window starts one block before the first changed block (a change can merge a block into the
//      previous one) and ends at the first block after the change at which the new parse "resynchronises":
//      a block boundary at the shifted old position with the same extent. The block parser is a function of
//      the lines from a block start onwards, so from that block on the old blocks are still correct;
//   3. only the window's blocks are rendered, sanitised and morphed into the live DOM; the blocks after it
//      keep their nodes and get their `data-line` numbers shifted when lines were added or removed.
//
// Everything that is not local to a block falls back to rendering the whole note again (still block by
// block, so the next edit can be incremental): headings (unique ids, table of contents), footnotes,
// reference definitions, a changed number of transclusions (their ids are numbered per document), a
// changed environment. Raw HTML that is not self-contained (an unclosed tag would swallow the following
// blocks in the browser) makes the document "whole": rendered and sanitised as one piece, as before.
// The result is the same DOM as a full render (test/incremental.test.js compares them for random edits).

import { frontmatterHTML, isHabit, parseBody, prepare, renderTokens } from "./render.js";
import { groupBlocks, separable } from "./segments.js";

/**
 * A reference definition (`[label]: url`) anywhere in a window forces a full render: it changes links elsewhere.
 * A definition may sit in a container too (`> [x]: url`, `- [x]: url`, `1. [x]: url`); such a line is taken for a
 * definition although it might be code (a false alarm only costs a full render).
 */
const REFERENCE_DEFINITION = /^(?:[ \t]*(?:>|[-+*][ \t]|\d{1,9}[.)][ \t]))*[ \t]*\[[^\]\n]*\]:/m;
const RESYNC_ATTEMPTS = 2;
const LOOKAHEAD_LINES = 2;

/** Ids that occur exactly once in each of the two trees. */
function uniqueIds(from, to) {
  const once = (root) => {
    const seen = new Set();
    const dup = new Set();
    for (const el of root.querySelectorAll("[id]")) (seen.has(el.id) ? dup : seen).add(el.id);
    for (const id of dup) seen.delete(id);
    return seen;
  };
  const a = once(from);
  const b = once(to);
  return new Set([...a].filter((id) => b.has(id)));
}

/** Offsets of line starts (line 0 starts at 0; a line starts after each `\n`). */
function lineStartsOf(text) {
  const starts = [0];
  for (let i = text.indexOf("\n"); i >= 0; i = text.indexOf("\n", i + 1)) starts.push(i + 1);
  return starts;
}

/** Index of the last line starting at or before `offset`. */
function lineAt(starts, offset) {
  let lo = 0;
  let hi = starts.length - 1;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (starts[mid] <= offset) lo = mid;
    else hi = mid - 1;
  }
  return lo;
}

function countNewlines(text, from, to) {
  let n = 0;
  for (let i = text.indexOf("\n", from); i >= 0 && i < to; i = text.indexOf("\n", i + 1)) n++;
  return n;
}

/** Index of the first block whose start line is greater than `line` (blocks.length when none). */
function firstBlockAfter(blocks, line) {
  let lo = 0;
  let hi = blocks.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (blocks[mid].start > line) hi = mid;
    else lo = mid + 1;
  }
  return lo;
}

export class PreviewDocument {
  /**
   * @param root the element whose children are the rendered note
   * @param deps `sanitize(html) -> DocumentFragment`, `morphdom(from, to, options) -> Node`, `morphOptions`
   */
  constructor(root, deps) {
    this.root = root;
    this.sanitize = deps.sanitize;
    this.morphdom = deps.morphdom;
    this.morphOptions = deps.morphOptions || {};
    this.reset();
  }

  /** Forgets the block structure (the DOM stays); the next update renders everything. */
  reset() {
    this.body = null;
    this.frontmatter = null;
    this.frontmatterNodes = [];
    this.blocks = null;
    this.tail = [];
    this.tailHtml = "";
    this.tailBlock = null;
    this.lineStarts = null;
    this.env = null;
    this.references = undefined;
    this.embedTotal = 0;
    this.last = { mode: "none" };
  }

  /** Nodes of the whole document in order (for tests and hooks). */
  allNodes() {
    return Array.from(this.root.childNodes);
  }

  /**
   * Brings the DOM to the state of `text`. `env` is the environment of the render (links, notes, labels ...);
   * pass `envChanged` when it is not the object of the previous call. `around(fn, hint)` runs the DOM change
   * (the caller keeps the scroll position); `hint` is set for an incremental change.
   * Returns `{ mode, changed }` where `changed` lists the new top-level nodes, or null for "everything".
   */
  update(text, env, { envChanged = false, around = (fn) => fn() } = {}) {
    const { body, frontmatter } = prepare(text);
    // The heading of the record depends on the key `habit`: all headings are rendered again when it comes or goes.
    const habit = isHabit(frontmatter);
    if (habit !== this.habit) envChanged = true;
    this.habit = habit;
    env = { ...env, habit };
    if (this.blocks && !envChanged && this.body !== null) {
      let result = null;
      try {
        result = this.incremental(body, frontmatter, around);
      } catch (error) {
        // the DOM may be half changed: start again from an empty page
        this.root.replaceChildren();
        this.reset();
        console.error("preview: incremental update failed, rendering again:", error);
      }
      if (result) return (this.last = result);
    }
    return (this.last = this.renderAll(body, frontmatter, env, around, !envChanged));
  }

  nodesOf(html) {
    return Array.from(this.sanitize(html).childNodes);
  }

  /**
   * Morphs the root into `wrapper`. morphdom can fail on a tree that the HTML parser would never produce
   * (it comes from the sanitiser, which is fed raw user HTML); then the page is rebuilt from the markup.
   */
  morphInto(wrapper, htmls, around) {
    // elements are matched by id (headings and `^id` blocks keep their identity), but only ids that are unique
    // in both trees: morphdom mixes up duplicate keys (user text can repeat a block id) and leaves a wrong DOM
    const unique = uniqueIds(this.root, wrapper);
    const getNodeKey = (node) => (node.id && unique.has(node.id) ? node.id : undefined);
    try {
      around(() => this.morphdom(this.root, wrapper, { ...this.morphOptions, childrenOnly: true, getNodeKey }));
    } catch (error) {
      console.error("preview: morphing failed, replacing the content:", error);
      around(() => this.root.replaceChildren(...htmls.flatMap((h) => this.nodesOf(h))));
    }
  }

  // ---- full render ---------------------------------------------------------------------------

  renderAll(body, frontmatter, env, around, reuse = false) {
    const docEnv = { ...env, embedSeq: { n: 0 } };
    const tokens = parseBody(body, docEnv);
    const groups = groupBlocks(tokens);
    const fit = separable(groups);
    const wrapper = this.root.ownerDocument.createElement("div");
    const frontmatterHtml = frontmatter !== null ? frontmatterHTML(frontmatter, env.labels) : "";
    const frontmatterNodes = frontmatterHtml ? this.nodesOf(frontmatterHtml) : [];

    if (!fit.ok) {
      // one piece: the browser nests whatever an unclosed tag swallows
      const html = renderTokens(tokens, { ...env, embedSeq: { n: 0 } });
      for (const n of frontmatterNodes) wrapper.appendChild(n);
      for (const n of this.nodesOf(html)) wrapper.appendChild(n);
      this.morphInto(wrapper, [frontmatterHtml, html], around);
      this.reset();
      return { mode: "whole", changed: null };
    }

    const metas = [];
    for (const g of groups) {
      if (g === fit.tail) continue;
      const before = docEnv.embedSeq.n;
      const html = renderTokens(tokens.slice(g.from, g.to), docEnv);
      metas.push({ g, html, embeds: docEnv.embedSeq.n - before });
    }
    const tailHtml = fit.tail ? renderTokens(tokens.slice(fit.tail.from, fit.tail.to), docEnv) : "";

    // A global change (a heading, a footnote, a reference) re-renders every block, but most of them come out
    // as the very same markup: only the blocks that differ are sanitised and morphed.
    if (reuse && this.blocks && this.blocks.length && frontmatter === this.frontmatter && tailHtml === this.tailHtml) {
      const done = this.reuseBlocks(metas, body, frontmatter, env, docEnv, around);
      if (done) return done;
    }

    const blocks = [];
    const lists = [];
    const htmls = [frontmatterHtml];
    for (const { g, html, embeds } of metas) {
      htmls.push(html);
      const nodes = this.nodesOf(html);
      lists.push(nodes);
      blocks.push({ start: g.start, end: g.end, nodes, heading: g.heading, toc: g.toc, embeds, html, lineEls: null });
    }
    htmls.push(tailHtml);
    const tailNodes = tailHtml ? this.nodesOf(tailHtml) : [];
    for (const n of frontmatterNodes) wrapper.appendChild(n);
    for (const list of lists) for (const n of list) wrapper.appendChild(n);
    for (const n of tailNodes) wrapper.appendChild(n);
    const expected = frontmatterNodes.length + lists.reduce((s, l) => s + l.length, 0) + tailNodes.length;

    this.morphInto(wrapper, htmls, around);

    const live = this.allNodes();
    if (live.length !== expected) {
      // cannot happen with morphdom; if it ever does, correctness wins over speed
      this.reset();
      return { mode: "full", changed: null };
    }
    let pos = frontmatterNodes.length;
    this.frontmatterNodes = live.slice(0, pos);
    for (let i = 0; i < blocks.length; i++) {
      blocks[i].nodes = live.slice(pos, pos + lists[i].length);
      pos += lists[i].length;
    }
    this.tail = live.slice(pos);
    this.tailHtml = tailHtml;
    this.tailBlock = null;
    this.blocks = blocks;
    this.body = body;
    this.frontmatter = frontmatter;
    this.env = env;
    this.references = docEnv.references;
    this.lineStarts = lineStartsOf(body);
    this.embedTotal = docEnv.embedSeq.n;
    return { mode: "full", changed: null };
  }

  /**
   * Brings the page to the new blocks by comparing their markup with the old ones: the equal blocks at the start
   * and at the end stay as they are, the rest is replaced. Null when it cannot be done (the caller renders all).
   */
  reuseBlocks(metas, body, frontmatter, env, docEnv, around) {
    const old = this.blocks;
    const n = metas.length;
    let i = 0;
    while (i < old.length && i < n && old[i].html === metas[i].html) i++; // (a null html never equals)
    let j = 0;
    while (j < old.length - i && j < n - i && old[old.length - 1 - j].html === metas[n - 1 - j].html) j++;
    const stop = old.length - j;
    const oldNodes = [];
    for (let k = i; k < stop; k++) for (const node of old[k].nodes) oldNodes.push(node);
    const fresh = metas.slice(i, n - j).map((m) => ({ ...m, nodes: this.nodesOf(m.html) }));
    const newNodes = [];
    for (const m of fresh) for (const node of m.nodes) newNodes.push(node);
    let live = [];
    try {
      around(
        () => {
          live = this.patch(oldNodes, newNodes, this.nodeAfter(stop));
        },
        { nodes: oldNodes, after: this.elementAfter(stop) },
      );
    } catch (error) {
      console.error("preview: updating the changed blocks failed, rendering again:", error);
      this.root.replaceChildren();
      this.reset();
      return null;
    }
    let pos = 0;
    const replaced = fresh.map(({ g, nodes, embeds, html }) => {
      const mine = live.slice(pos, pos + nodes.length);
      pos += nodes.length;
      return { start: g.start, end: g.end, nodes: mine, heading: g.heading, toc: g.toc, embeds, html, lineEls: null };
    });
    const kept = old.slice(0, i).concat(replaced, old.slice(stop));
    kept.forEach((b, k) => {
      // equal markup, but a block without `data-line` (raw HTML) may sit on other lines
      b.start = metas[k].g.start;
      b.end = metas[k].g.end;
      b.heading = metas[k].g.heading;
      b.toc = metas[k].g.toc;
      b.embeds = metas[k].embeds;
    });
    this.blocks = kept;
    this.body = body;
    this.frontmatter = frontmatter;
    this.env = env;
    this.references = docEnv.references;
    this.lineStarts = lineStartsOf(body);
    this.embedTotal = docEnv.embedSeq.n;
    return { mode: "full", changed: live, reused: i + j };
  }

  // ---- incremental update --------------------------------------------------------------------

  windowEnv(embedsBefore) {
    return { ...this.env, references: this.references, embedSeq: { n: embedsBefore } };
  }

  /** The first node after block index `k` (the point where new nodes are inserted), or null. */
  nodeAfter(k) {
    for (let i = k; i < this.blocks.length; i++) if (this.blocks[i].nodes.length) return this.blocks[i].nodes[0];
    return this.tail.length ? this.tail[0] : null;
  }

  elementAfter(k) {
    for (let i = k; i < this.blocks.length; i++) {
      const el = this.blocks[i].nodes.find((n) => n.nodeType === 1);
      if (el) return el;
    }
    return this.tail.find((n) => n.nodeType === 1) || null;
  }

  incremental(body, frontmatter, around) {
    let result = { mode: "none", changed: [] };
    if (body !== this.body) {
      result = this.patchBody(body, around);
      if (!result) return null;
    }
    if (frontmatter !== this.frontmatter) this.patchFrontmatter(frontmatter, around);
    return result;
  }

  patchFrontmatter(frontmatter, around) {
    const nodes = frontmatter !== null ? this.nodesOf(frontmatterHTML(frontmatter, this.env.labels)) : [];
    const before = this.blocks.length ? this.nodeAfter(0) : this.tail[0] || null;
    around(() => {
      this.frontmatterNodes = this.patch(this.frontmatterNodes, nodes, before);
    });
    this.frontmatter = frontmatter;
  }

  /** Re-renders the window of blocks around the change. Returns null when a full render is needed. */
  patchBody(body, around) {
    const old = this.body;
    const blocks = this.blocks;
    if (blocks.length === 0) return null;

    // 1. what changed: common prefix and suffix
    const shorter = Math.min(old.length, body.length);
    let p = 0;
    while (p < shorter && old.charCodeAt(p) === body.charCodeAt(p)) p++;
    let s = 0;
    const maxSuffix = shorter - p;
    while (s < maxSuffix && old.charCodeAt(old.length - 1 - s) === body.charCodeAt(body.length - 1 - s)) s++;
    const oldEnd = old.length - s;
    const newEnd = body.length - s;
    const starts = this.lineStarts;
    const firstLine = lineAt(starts, p);
    // the last old line the change touches: the one holding the first unchanged character, unless the unchanged
    // text starts a line in both texts (lines were inserted or removed as a whole)
    const alignedEnd = (oldEnd === 0 || old.charCodeAt(oldEnd - 1) === 10) && (newEnd === 0 || body.charCodeAt(newEnd - 1) === 10);
    const lastLine = lineAt(starts, oldEnd) - (alignedEnd ? 1 : 0);
    const delta = countNewlines(body, p, newEnd) - countNewlines(old, p, oldEnd);
    const charShift = body.length - old.length;
    const offsetOf = (line) => (line < starts.length ? starts[line] : old.length);

    // 2. the window: one block before the change ... the first block that parses the same again
    // The block before is only affected when the change reaches the first lines of the containing block: the
    // block parser decides where a block ends by looking at the next line (a table header needs two).
    const containing = firstBlockAfter(blocks, firstLine) - 1;
    const first = containing <= 0 || firstLine > blocks[containing].start + LOOKAHEAD_LINES ? Math.max(0, containing) : containing - 1;
    const startLine = first === 0 ? 0 : blocks[first].start;
    const startOffset = offsetOf(startLine);
    let embedsBefore = 0;
    if (this.embedTotal > 0) for (let i = 0; i < first; i++) embedsBefore += blocks[i].embeds;

    let found = null;
    let k = firstBlockAfter(blocks, lastLine);
    for (let attempt = 0; attempt < RESYNC_ATTEMPTS && k < blocks.length; attempt++, k++) {
      const sliceEnd = (k + 1 < blocks.length ? offsetOf(blocks[k + 1].end) : old.length) + charShift;
      const env = this.windowEnv(embedsBefore);
      const tokens = parseBody(body.slice(startOffset, sliceEnd), env, startLine);
      const groups = groupBlocks(tokens);
      const target = blocks[k].start + delta;
      const at = groups.findIndex((g) => g.mapped && g.start === target);
      if (at >= 0 && groups[at].end === blocks[k].end + delta && groups.slice(0, at).every((g) => g.mapped && g.end <= target)) {
        found = { stop: k, tokens, groups: groups.slice(0, at), env };
        break;
      }
    }
    if (!found) {
      // no resynchronisation: everything from the window start to the end of the note is re-parsed
      if (this.tail.length) return null;
      const env = this.windowEnv(embedsBefore);
      const tokens = parseBody(body.slice(startOffset), env, startLine);
      const groups = groupBlocks(tokens);
      if (groups.some((g) => !g.mapped)) return null;
      found = { stop: blocks.length, tokens, groups, env };
    }
    const { stop, tokens, env } = found;

    // 3. is the window local? (anything global is rendered as a whole)
    const oldWindowEnd = stop < blocks.length ? offsetOf(blocks[stop].start) : old.length;
    const newWindowEnd = stop < blocks.length ? oldWindowEnd + charShift : body.length;
    const oldText = old.slice(startOffset, oldWindowEnd);
    const newText = body.slice(startOffset, newWindowEnd);
    if (oldText.includes("[^") || newText.includes("[^")) return null; // footnotes are numbered per document
    if (REFERENCE_DEFINITION.test(oldText) || REFERENCE_DEFINITION.test(newText)) return null;

    // Headings at the start of the window that lie entirely before the change are the same blocks as
    // before: they stay as they are (their ids are unique across the note, a window parse cannot know that).
    let keep = 0;
    while (first + keep < stop && keep < found.groups.length) {
      const b = blocks[first + keep];
      const g = found.groups[keep];
      if (!(b.heading || b.toc) || b.end > firstLine || !g.mapped || g.start !== b.start || g.end !== b.end || !(g.heading || g.toc)) break;
      keep++;
    }
    const groups = found.groups.slice(keep);
    const start = first + keep;
    for (let i = start; i < stop; i++) if (blocks[i].heading || blocks[i].toc) return null;
    for (const g of groups) if (g.heading || g.toc) return null;
    if (!separable(groups).ok) return null;

    for (let i = first; i < start; i++) env.embedSeq.n += blocks[i].embeds;
    const rendered = [];
    let newEmbeds = 0;
    for (const g of groups) {
      const before = env.embedSeq.n;
      const html = renderTokens(tokens.slice(g.from, g.to), env);
      const nodes = this.nodesOf(html);
      const embeds = env.embedSeq.n - before;
      newEmbeds += embeds;
      rendered.push({ g, nodes, embeds, html });
    }
    let oldEmbeds = 0;
    for (let i = start; i < stop; i++) oldEmbeds += blocks[i].embeds;
    if (newEmbeds !== oldEmbeds) return null; // later transclusions would be numbered differently

    // 4. patch the DOM
    const oldNodes = [];
    for (let i = start; i < stop; i++) for (const n of blocks[i].nodes) oldNodes.push(n);
    const newNodes = [];
    for (const r of rendered) for (const n of r.nodes) newNodes.push(n);
    const insertBefore = this.nodeAfter(stop);
    let live = [];
    around(
      () => {
        live = this.patch(oldNodes, newNodes, insertBefore);
      },
      { nodes: oldNodes, after: this.elementAfter(stop) },
    );

    let pos = 0;
    const replaced = rendered.map(({ g, nodes, embeds, html }) => {
      const mine = live.slice(pos, pos + nodes.length);
      pos += nodes.length;
      return { start: g.start, end: g.end, nodes: mine, heading: g.heading, toc: g.toc, embeds, html, lineEls: null };
    });
    const tailBlocks = blocks.slice(stop);
    if (delta !== 0) {
      for (const b of tailBlocks) {
        b.start += delta;
        b.end += delta;
        shiftLines(b, delta);
        b.html = null; // the stored markup holds the old line numbers: not comparable any more (see reuseBlocks)
      }
      // the footnote list keeps the source lines of the definitions
      if (this.tail.length) shiftLines((this.tailBlock ||= { nodes: this.tail, lineEls: null }), delta, lastLine);
      this.tailHtml = null;
    }
    this.blocks = blocks.slice(0, start).concat(replaced, tailBlocks);

    // 5. line table of the new text
    const middle = [];
    const middleEnd = alignedEnd ? newEnd - 1 : newEnd; // an aligned end: the next line start is the first of the old ones kept below
    for (let i = body.indexOf("\n", p); i >= 0 && i < middleEnd; i = body.indexOf("\n", i + 1)) middle.push(i + 1);
    const lines = starts.slice(0, firstLine + 1).concat(middle);
    for (let i = lastLine + 1; i < starts.length; i++) {
      const start = starts[i] + charShift;
      if (start !== lines[lines.length - 1]) lines.push(start); // whole lines removed: the next one starts where the first changed line did
    }
    this.lineStarts = lines;
    this.body = body;
    return { mode: "incremental", changed: live, window: { first: start, stop, blocks: this.blocks.length, chars: newText.length } };
  }

  /**
   * Makes the live nodes `oldNodes` look like `newNodes` (detached): elements of the same tag are morphed in
   * place (kept state: open <details>, rendered diagrams), the rest replaced, inserted or removed.
   * Returns the live nodes in the order of `newNodes`.
   */
  patch(oldNodes, newNodes, insertBefore) {
    const out = [];
    const common = Math.min(oldNodes.length, newNodes.length);
    for (let i = 0; i < common; i++) {
      const a = oldNodes[i];
      const b = newNodes[i];
      if (a.nodeType === 1 && b.nodeType === 1 && a.nodeName === b.nodeName) {
        const unique = uniqueIds(a, b);
        out.push(this.morphdom(a, b, { ...this.morphOptions, getNodeKey: (node) => (node.id && unique.has(node.id) ? node.id : undefined) }));
      } else if (a.nodeType === 3 && b.nodeType === 3) {
        if (a.nodeValue !== b.nodeValue) a.nodeValue = b.nodeValue;
        out.push(a);
      } else {
        this.root.replaceChild(b, a);
        out.push(b);
      }
    }
    for (let i = common; i < oldNodes.length; i++) this.root.removeChild(oldNodes[i]);
    for (let i = common; i < newNodes.length; i++) {
      this.root.insertBefore(newNodes[i], insertBefore);
      out.push(newNodes[i]);
    }
    return out;
  }
}

/** Adds `delta` to the source lines after `after` in the attributes of a block's elements (all of them come from the renderer). */
function shiftLines(block, delta, after = -1) {
  if (!block.lineEls) {
    const els = [];
    for (const n of block.nodes) {
      if (n.nodeType !== 1) continue;
      if (n.hasAttribute("data-line")) els.push(n);
      for (const e of n.querySelectorAll("[data-line]")) els.push(e);
    }
    block.lineEls = els;
  }
  for (const el of block.lineEls) {
    const line = Number(el.getAttribute("data-line"));
    if (line <= after) continue; // before the change (the footnote list holds definitions from anywhere in the note)
    el.setAttribute("data-line", String(line + delta));
    const end = el.getAttribute("data-line-end");
    if (end !== null) el.setAttribute("data-line-end", String(Number(end) + delta));
  }
}
