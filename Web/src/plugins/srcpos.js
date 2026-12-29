// Where the text of the page is in the source (docs/04, "Výběr a vstup do editace"). The parser knows it: every inline rule
// is run at a position of the text of its block, so the text it makes can be given the position it comes from, instead of the
// page and the editor each working out what a line shows and comparing words.
//
// The text of an element is described on the element, in `data-sm` (see `TextMap`): the runs of the text that is directly in it,
// each with the line (relative to the block: `data-line` of the nearest element that has one, so it stays right when the page shifts
// the lines of a block, `preview-doc.js`) and the column (UTF-16 units of the source line, container prefixes such as `> ` and
// `- ` included) it is from. A run that is not the source character for character (an escape `\*`, an entity `&amp;`) is atomic:
// a point inside it is its start or its end. What the page makes up (a chip, the number of a note, the name of a link) has the
// position of the start of its token on its element (`data-sp`). No element is added: the attributes are on the ones the page has.
//
// The positions are kept as segments on the text tokens, `{ c, n, s, l, a }`: `n` characters from `c` of the content come from
// `l` characters of the text of the inline from `s`, `a` when they are not the same characters. Everything that cuts or splits
// the content of a token has to cut the segments the same way (`cutToken`, `sliceSegs`).
//
// Only when the host asks for the marks of the lines (`env.lineMarks`), as `linemarks.js` does.

const SEGS = "note62Segs";

/**
 * The segments of the part `[from, to)` of the content they belong to, rebased to start at 0. `cursor` (`{ i: 0 }`) lets a run of
 * slices that go forward skip what is behind them, so that cutting the text of a long paragraph in pieces is not quadratic.
 */
export function sliceSegs(segs, from, to, cursor = { i: 0 }) {
  const out = [];
  if (!segs) return out;
  while (cursor.i < segs.length && segs[cursor.i].c + segs[cursor.i].n <= from) cursor.i++;
  for (let k = cursor.i; k < segs.length && segs[k].c < to; k++) {
    const seg = segs[k];
    const lo = Math.max(seg.c, from);
    const hi = Math.min(seg.c + seg.n, to);
    if (hi <= lo) continue;
    if (seg.a) out.push({ ...seg, c: lo - from, n: hi - lo });
    else out.push({ c: lo - from, n: hi - lo, s: seg.s + (lo - seg.c), l: hi - lo, a: false });
  }
  return out;
}

/** The segments of a text token. */
export function segsOf(token) {
  return token[SEGS] || [];
}

/** The segments of a text token that its content still has (emphasis leaves a token of its delimiters empty). */
function liveSegs(token) {
  return sliceSegs(segsOf(token), 0, token.content.length);
}

/** Keeps the segments of a token whose content was cut to the part `[from, to)` of what it was. */
export function cutToken(token, from, to) {
  if (token[SEGS]) token[SEGS] = sliceSegs(token[SEGS], from, to);
}

/** Gives a token the segments of the part `[from, to)` of the content of `source`. */
export function inheritSegs(token, source, from, to) {
  if (source[SEGS]) token[SEGS] = sliceSegs(source[SEGS], from, to);
}

/** Shows other text than the source has: the whole of it stands for the whole of what the token came from. */
export function replaceContent(token, content) {
  const segs = liveSegs(token);
  token.content = content;
  if (!segs.length) return;
  const first = segs[0];
  const last = segs[segs.length - 1];
  token[SEGS] = [{ c: 0, n: content.length, s: first.s, l: last.s + last.l - first.s, a: true }];
}

/** ` data-sp="line:column"` of a token that has a position, or nothing. */
export function spAttr(token) {
  return token && token.note62Pos ? ` data-sp="${token.note62Pos}"` : "";
}

const isText = (token) => token.type === "text" || token.type === "text_special";

/** The characters the parser put in the pending text itself (a `^` no rule wants) are the ones right before the position `end`. */
function noteGap(state, end) {
  const kept = state.note62Pending || (state.note62Pending = []);
  const total = kept.length ? kept[kept.length - 1].c + kept[kept.length - 1].n : 0;
  if (state.pending.length > total) {
    const gap = state.pending.length - total;
    kept.push({ c: total, n: gap, s: end - gap, l: gap, a: false });
  }
}

function wanted(state) {
  const env = state.env;
  return !!(env && env.lineMarks && env.srcPos && !env.nested);
}

/** What a rule leaves of its work, as segments: the characters it added to the pending text, or the text tokens it pushed. */
function wrapInlineRule(fn) {
  return (state, silent) => {
    if (silent || !wanted(state)) return fn(state, silent);
    const start = state.pos;
    noteGap(state, start);
    state.note62Trim = 0;
    const tokens = state.tokens.length;
    const pending = state.pending.length;
    const flushes = state.note62Flushes || 0;
    const done = fn(state, silent);
    if (!done) return done;
    if ((state.note62Flushes || 0) === flushes) {
      const now = state.pending.length;
      if (now > pending) {
        const kept = (state.note62Pending ||= []);
        const last = kept[kept.length - 1];
        const length = state.pos - start;
        // the plain text rule runs for every run of text: a run that goes on from the one before it is the same segment
        if (last && !last.a && last.c + last.n === pending && last.s + last.l === start && length === now - pending) last.n += length, (last.l += length);
        else kept.push({ c: pending, n: now - pending, s: start, l: length, a: false });
      }
      else if (now < pending) state.note62Pending = sliceSegs(state.note62Pending, 0, now);
    }
    // what the rule pushed itself: the delimiters of emphasis, `$` that opens no formula, an escape, an entity
    // a rule that took the end of the pending text for its own (the scheme of an address) starts where that did
    let at = start - (state.note62Trim || 0);
    for (let i = tokens; i < state.tokens.length; i++) {
      const token = state.tokens[i];
      if (token[SEGS]) continue;
      if (!isText(token)) {
        if (token.note62At === undefined) token.note62At = start - (state.note62Trim || 0);
        continue;
      }
      const length = token.type === "text_special" && token.markup ? token.markup.length : token.content.length;
      const same = length === token.content.length && state.src.startsWith(token.content, at);
      // a token that is not the text it comes from (the text of `<mailto:x>`) is the whole of what the rule read
      const origin = start - (state.note62Trim || 0);
      token[SEGS] = [same ? { c: 0, n: token.content.length, s: at, l: length, a: false } : { c: 0, n: token.content.length, s: origin, l: state.pos - origin, a: true }];
      at += length;
    }
    return done;
  };
}

/** The text and the segments of the text tokens of `children` as one: `{ text, segs }`. */
function flatten(children) {
  let text = "";
  const segs = [];
  for (const token of children) {
    if (!isText(token)) continue;
    for (const seg of liveSegs(token)) segs.push({ ...seg, c: seg.c + text.length });
    text += token.content;
  }
  return { text, segs };
}

/**
 * A rule that splits or joins text tokens (the linkify rule, `text_join`, `fragments_join`) without losing where the text is
 * from. `holders` gives what has the tokens: the inlines of a core rule (`children`), the state of an inline one (`tokens`).
 */
function wrapSplitJoin(fn, holders) {
  const list = (holder) => holder.children || holder.tokens;
  return (state) => {
    if (!wanted(state)) return fn(state);
    const owners = holders(state);
    const before = owners.map((owner) => flatten(list(owner)));
    fn(state);
    owners.forEach((inline, k) => {
      if (flatten(list(inline)).text !== before[k].text) return;
      let at = 0;
      const cursor = { i: 0 };
      for (const token of list(inline)) {
        if (!isText(token)) continue;
        token[SEGS] = sliceSegs(before[k].segs, at, at + token.content.length, cursor);
        at += token.content.length;
      }
    });
  };
}

/** The column in the source line `line` where the content line `text` of an inline starts, or -1. */
function lineColumn(sourceLines, line, text, last, cursors, cell) {
  const source = sourceLines[line];
  if (source === undefined) return -1;
  // the content lines are the ends of the source lines (the last one without the white space the parser trimmed)
  // (not for a table cell: its text is not the end of the line, the cells are taken in the order of the line)
  for (const end of cell ? [] : last ? [source.trimEnd().length, source.length] : [source.length]) {
    if (end >= text.length && source.startsWith(text, end - text.length)) return end - text.length;
  }
  // a table cell, a heading with closing marks: somewhere in the line, after the one before it
  const found = source.indexOf(text, cursors.get(line) || 0);
  if (found >= 0) cursors.set(line, found + text.length);
  return found;
}

/**
 * The text of one element, as the page draws it: the runs of text that are directly in the element (not in an element inside it),
 * in order. `data-sm` is a list of entries separated by spaces: `-n` is `n` characters that have no position (a line break the
 * page draws, text it made up), `line:column+n` is `n` characters that are the source from that position, `line:column+n/l` is `n`
 * characters that are `l` characters of the source (an escape, an entity). The line is relative to the block (`data-line`).
 */
class TextMap {
  constructor(token) {
    this.token = token;
    this.entries = [];
    this.dead = false;
  }

  /** `n` more characters of the text of the element: from `spot` (`{ rel, col, l }`) of the source, or without a position. */
  add(n, spot) {
    if (n <= 0) return;
    const last = this.entries[this.entries.length - 1];
    if (!spot) {
      if (last && last.gap) last.n += n;
      else this.entries.push({ gap: true, n });
    } else if (last && !last.gap && !spot.l && !last.l && last.rel === spot.rel && last.col + last.n === spot.col) last.n += n;
    else this.entries.push({ n, rel: spot.rel, col: spot.col, l: spot.l });
  }

  finish() {
    if (this.dead || this.entries.every((e) => e.gap)) return;
    const text = this.entries.map((e) => (e.gap ? `-${e.n}` : `${e.rel}:${e.col}+${e.n}${e.l ? `/${e.l}` : ""}`));
    this.token.attrSet("data-sm", text.join(" "));
  }
}

// The tags the sanitiser keeps (docs/02): any other is taken away and its text moves into the parent, which the maps cannot follow.
const KEPT_TAGS = new Set(["a", "abbr", "b", "bdi", "bdo", "br", "cite", "code", "del", "details", "dfn", "em", "i", "img", "ins", "kbd", "mark", "q", "s", "samp", "small", "span", "strong", "sub", "summary", "sup", "time", "u", "var", "wbr"]);

const VOID_TAGS = new Set(["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]);

/** Raw HTML of the note makes elements the tokens do not tell of: its text is kept apart in `maps`, and a tag that does not close in place gives the inline up. */
function rawTag(maps, html) {
  const tag = /^<(\/?)([A-Za-z][A-Za-z0-9-]*)/.exec(html);
  if (!tag) return; // a comment, a declaration: no element
  const name = tag[2].toLowerCase();
  if (!KEPT_TAGS.has(name)) {
    for (const map of maps) map.dead = true;
    return;
  }
  if (tag[1]) {
    const open = maps[maps.length - 1];
    if (maps.length > 1 && open.raw === name) maps.pop();
    else for (const map of maps) map.dead = true;
  } else if (!VOID_TAGS.has(name) && !html.endsWith("/>")) {
    const map = new TextMap(null);
    map.dead = true;
    map.raw = name;
    maps.push(map);
  }
}

/** Puts the positions on the tokens of every inline of the page: the last rule, when the attributes of the blocks are there. */
function positionRule(state) {
  if (!wanted(state)) return;
  const sourceLines = state.src.split("\n");
  const cursors = new Map();
  const opens = []; // the open tokens of the elements the page draws (a hidden paragraph is not one)
  const holders = new Set();
  for (const token of state.tokens) {
    if (token.nesting > 0 && !token.hidden) opens.push(token);
    if (token.nesting < 0 && !token.hidden) opens.pop();
    if (token.type !== "inline" || !token.children || !token.map || token.note62NoPosition) continue;
    const found = opens.findLast((open) => open.attrGet("data-line") !== null)?.attrGet("data-line");
    if (found === undefined) continue;
    const base = Number(found);
    const cell = /^t[dh]$/.test(opens.findLast((open) => !open.hidden)?.tag || "");
    const texts = token.content.split("\n");
    const columns = texts.map((text, k) => (text === "" ? -1 : lineColumn(sourceLines, token.map[0] + k, text, k === texts.length - 1, cursors, cell)));
    // the line starts of the content, to find the line and the column of an offset
    const starts = [0];
    for (let i = token.content.indexOf("\n"); i !== -1; i = token.content.indexOf("\n", i + 1)) starts.push(i + 1);
    const where = (offset) => {
      let lo = 0;
      let hi = starts.length - 1;
      while (lo < hi) {
        const mid = (lo + hi + 1) >> 1;
        if (starts[mid] > offset) hi = mid - 1;
        else lo = mid;
      }
      const k = lo;
      return columns[k] < 0 ? null : { rel: token.map[0] + k - base, col: columns[k] + offset - starts[k] };
    };
    // the text of an element is described on the element: raw HTML makes elements the tokens do not tell of, so such an inline has none
    const holder = opens.findLast((open) => !open.hidden);
    const maps = holder ? [new TextMap(holder)] : [];
    if (maps.length && holders.has(holder)) {
      // a second inline in an element (it would follow the first in the text of the element): the element is not described
      holder.attrs = (holder.attrs || []).filter(([name]) => name !== "data-sm");
      maps[0].dead = true;
    }
    if (holder) holders.add(holder);
    for (const child of token.children) {
      if (isText(child)) {
        let at = 0;
        for (const seg of liveSegs(child)) {
          const spot = where(seg.s);
          maps[maps.length - 1]?.add(seg.c - at, null);
          if (spot) maps[maps.length - 1]?.add(seg.n, { ...spot, l: seg.a ? seg.l : 0 });
          else maps[maps.length - 1]?.add(seg.n, null);
          at = seg.c + seg.n;
        }
        maps[maps.length - 1]?.add(child.content.length - at, null);
        continue;
      }
      if (child.type === "softbreak" || child.type === "hardbreak") maps[maps.length - 1]?.add(1, null);
      if (child.type === "html_inline" && !(child.meta && child.meta.generated) && maps.length) rawTag(maps, child.content);
      if (child.tag && child.nesting > 0 && maps.length) maps.push(new TextMap(child));
      else if (child.tag && child.nesting < 0 && maps.length > 1 && !maps[maps.length - 1].raw) maps.pop().finish();
      else if (child.tag && child.nesting < 0 && maps.length > 1) for (const map of maps) map.dead = true;
      // an emphasis opens at the last of its delimiter tokens: `**` is one `*` token of its text then an `**` token (`strong_open`)
      let offset = child.note62At;
      const first = segsOf(child)[0];
      if (offset === undefined && first) offset = first.s - Math.max(0, (child.markup || "").length - first.l);
      const at = offset === undefined ? null : where(offset);
      if (!at) continue;
      child.note62Pos = `${at.rel}:${at.col}`;
      if (child.tag && child.nesting >= 0 && child.type !== "softbreak" && child.type !== "hardbreak") child.attrSet("data-sp", child.note62Pos);
    }
    if (maps.length) maps[0].finish();
  }
}

export default function srcPosPlugin(md) {
  const State = md.inline.State.prototype;
  if (!State.note62Patched) {
    const pushPending = State.pushPending;
    State.pushPending = function () {
      // the prototype is shared by every instance of markdown-it: a state that does not want positions is left alone
      if (!wanted(this)) return pushPending.call(this);
      if (this.note62Pending) {
        noteGap(this, this.pos);
        const total = this.note62Pending.length ? this.note62Pending[this.note62Pending.length - 1] : null;
        this.note62Trim = total ? total.c + total.n - this.pending.length : 0;
      }
      const segs = this.note62Pending ? sliceSegs(this.note62Pending, 0, this.pending.length) : null;
      const token = pushPending.call(this);
      if (segs) token[SEGS] = segs;
      this.note62Pending = [];
      this.note62Flushes = (this.note62Flushes || 0) + 1;
      return token;
    };
    State.note62Patched = true;
  }
  // the rules are wrapped where they stand, so this plugin comes after every one that adds a rule
  for (const rule of [...md.inline.ruler.__rules__]) md.inline.ruler.at(rule.name, wrapInlineRule(rule.fn), { alt: rule.alt });
  const inlines = (state) => state.tokens.filter((t) => t.type === "inline" && t.children);
  for (const name of ["linkify", "text_join"]) {
    const rule = md.core.ruler.__rules__.find((r) => r.name === name);
    if (rule) md.core.ruler.at(name, wrapSplitJoin(rule.fn, inlines));
  }
  const join = md.inline.ruler2.__rules__.find((r) => r.name === "fragments_join");
  if (join) md.inline.ruler2.at("fragments_join", wrapSplitJoin(join.fn, (state) => [state]));
  md.core.ruler.push("note62_src_positions", positionRule);

  const rawHtml = md.renderer.rules.html_inline;
  md.renderer.rules.html_inline = (tokens, idx, ...rest) => {
    const html = rawHtml ? rawHtml(tokens, idx, ...rest) : tokens[idx].content;
    const generated = tokens[idx].meta && tokens[idx].meta.generated;
    return generated && tokens[idx].note62Pos ? html.replace(/^<([a-z]+)/i, `<$1${spAttr(tokens[idx])}`) : html;
  };
}
