// Where the text of the page is in the source (docs/04, "Výběr a vstup do editace"). The parser knows it: every inline rule
// is run at a position of the text of its block, so the text it makes can be given the position it comes from, instead of the
// page and the editor each working out what a line shows and comparing words.
//
// A run of text that is the same characters as the source (`1:1`) is drawn as `<span data-sp="line:column">`: the line is
// relative to the block (`data-line` of the nearest element that has one, so it stays right when the page shifts the lines
// of a block, `preview-doc.js`), the column counts UTF-16 units of the source line, container prefixes (`> `, `- `) included.
// A run that is not (an escape `\*`, an entity `&amp;`) is atomic: `data-sl` is the length of what it is in the source, and a
// point inside it is its start or its end. What the page makes up (a chip, the number of a note, the name of a link) has the
// position of the start of its token on the element (`data-sp`).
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
  return !!(state.env && state.env.lineMarks && !state.env.nested);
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
      if (now > pending) (state.note62Pending ||= []).push({ c: pending, n: now - pending, s: start, l: state.pos - start, a: false });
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
function lineColumn(sourceLines, line, text, last, cursors) {
  const source = sourceLines[line];
  if (source === undefined) return -1;
  // the content lines are the ends of the source lines (the last one without the white space the parser trimmed)
  for (const end of last ? [source.trimEnd().length, source.length] : [source.length]) {
    if (end >= text.length && source.startsWith(text, end - text.length)) return end - text.length;
  }
  // a table cell, a heading with closing marks: somewhere in the line, after the one before it
  const found = source.indexOf(text, cursors.get(line) || 0);
  if (found >= 0) cursors.set(line, found + text.length);
  return found;
}

/** Puts the positions on the tokens of every inline of the page: the last rule, when the attributes of the blocks are there. */
function positionRule(state) {
  if (!wanted(state)) return;
  const sourceLines = state.src.split("\n");
  const cursors = new Map();
  const bases = []; // the `data-line` of the open elements, null where an element has none
  for (const token of state.tokens) {
    if (token.nesting > 0 && !token.hidden) bases.push(token.attrGet("data-line"));
    if (token.nesting < 0 && !token.hidden) bases.pop();
    if (token.type !== "inline" || !token.children || !token.map || token.note62NoPosition) continue;
    const found = bases.findLast((b) => b !== null && b !== undefined);
    if (found === undefined) continue;
    const base = Number(found);
    const texts = token.content.split("\n");
    const columns = texts.map((text, k) => (text === "" ? -1 : lineColumn(sourceLines, token.map[0] + k, text, k === texts.length - 1, cursors)));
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
    for (const child of token.children) {
      if (isText(child)) {
        const spans = [];
        for (const seg of liveSegs(child)) {
          const at = where(seg.s);
          if (!at) continue;
          const last = spans[spans.length - 1];
          if (last && !seg.a && !last.a && last.c + last.n === seg.c && last.rel === at.rel && last.col + last.l === at.col) {
            last.n += seg.n;
            last.l += seg.l;
          } else spans.push({ c: seg.c, n: seg.n, l: seg.l, a: seg.a, ...at });
        }
        if (spans.length) child.note62Sp = spans;
        continue;
      }
      // an emphasis opens at the last of its delimiter tokens: `**` is one `*` token of its text then an `**` token (`strong_open`)
      let offset = child.note62At;
      const first = segsOf(child)[0];
      if (offset === undefined && first) offset = first.s - Math.max(0, (child.markup || "").length - first.l);
      const at = offset === undefined ? null : where(offset);
      if (!at) continue;
      child.note62Pos = `${at.rel}:${at.col}`;
      if (child.tag && child.nesting >= 0 && child.type !== "softbreak" && child.type !== "hardbreak") child.attrSet("data-sp", child.note62Pos);
    }
  }
}

export default function srcPosPlugin(md) {
  const State = md.inline.State.prototype;
  if (!State.note62Patched) {
    const pushPending = State.pushPending;
    State.pushPending = function () {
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

  const escape = md.utils.escapeHtml;
  md.renderer.rules.text = (tokens, idx) => {
    const token = tokens[idx];
    if (!token.note62Sp) return escape(token.content);
    let html = "";
    let at = 0;
    for (const span of token.note62Sp) {
      html += escape(token.content.slice(at, span.c));
      const length = span.a ? ` data-sl="${span.l}"` : "";
      html += `<span data-sp="${span.rel}:${span.col}"${length}>${escape(token.content.slice(span.c, span.c + span.n))}</span>`;
      at = span.c + span.n;
    }
    return html + escape(token.content.slice(at));
  };
  const rawHtml = md.renderer.rules.html_inline;
  md.renderer.rules.html_inline = (tokens, idx, ...rest) => {
    const html = rawHtml ? rawHtml(tokens, idx, ...rest) : tokens[idx].content;
    const generated = tokens[idx].meta && tokens[idx].meta.generated;
    return generated && tokens[idx].note62Pos ? html.replace(/^<([a-z]+)/i, `<$1${spAttr(tokens[idx])}`) : html;
  };
}
