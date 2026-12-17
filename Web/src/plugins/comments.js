// `%% hidden %%` comments (docs/02). Block form can span several lines and blank lines;
// inline form lives inside one paragraph. An unclosed `%%` stays plain text.

/**
 * Where a comment that starts before `from` ends: the next `%%` that is not escaped (`\%%`) and not in a code span, before
 * `limit`; -1 when there is none. A closer in code or behind a backslash is text, as the editor reads it.
 */
function findClose(src, from, limit) {
  for (let i = from; i < limit; i++) {
    const c = src.charCodeAt(i);
    if (c === 0x5c) {
      i++; // the backslash takes the next character
    } else if (c === 0x60) {
      let ticks = 1;
      while (src.charCodeAt(i + ticks) === 0x60) ticks++;
      const run = "`".repeat(ticks);
      // a code span ends at a run of the same length; without one the backticks are text
      const end = src.indexOf(run, i + ticks);
      i = end === -1 || end >= limit ? i + ticks - 1 : end + ticks - 1;
    } else if (c === 0x25 && src.charCodeAt(i + 1) === 0x25) {
      return i;
    }
  }
  return -1;
}

function commentBlock(state, startLine, endLine, silent) {
  if (state.sCount[startLine] - state.blkIndent >= 4) return false;
  const pos = state.bMarks[startLine] + state.tShift[startLine];
  if (state.src.charCodeAt(pos) !== 0x25 || state.src.charCodeAt(pos + 1) !== 0x25) return false;
  const close = findClose(state.src, pos + 2, state.eMarks[endLine - 1]);
  if (close < 0) return false;
  let last = startLine;
  while (last < endLine - 1 && state.eMarks[last] < close + 2) last++;
  // only a comment when nothing but whitespace follows the closing marker on its line
  if (state.src.slice(close + 2, state.eMarks[last]).trim() !== "") return false;
  if (silent) return true;
  state.line = last + 1;
  return true;
}

function commentInline(state, silent) {
  const start = state.pos;
  if (state.src.charCodeAt(start) !== 0x25 || state.src.charCodeAt(start + 1) !== 0x25) return false;
  const close = findClose(state.src, start + 2, state.posMax);
  if (close < 0) return false;
  // nothing is shown, and the lines it spans are counted by `linemarks.js` from the position in the source
  state.pos = close + 2;
  return true;
}

export default function commentsPlugin(md) {
  md.block.ruler.before("paragraph", "note62_comment", commentBlock, {
    alt: ["paragraph", "reference", "blockquote", "list"],
  });
  md.inline.ruler.before("emphasis", "note62_comment", commentInline);
}
