// `%% hidden %%` comments (docs/02). Block form can span several lines and blank lines;
// inline form lives inside one paragraph. An unclosed `%%` stays plain text.

function commentBlock(state, startLine, endLine, silent) {
  if (state.sCount[startLine] - state.blkIndent >= 4) return false;
  const pos = state.bMarks[startLine] + state.tShift[startLine];
  if (state.src.charCodeAt(pos) !== 0x25 || state.src.charCodeAt(pos + 1) !== 0x25) return false;
  const close = state.src.indexOf("%%", pos + 2);
  if (close < 0 || close >= state.eMarks[endLine - 1]) return false;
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
  const close = state.src.indexOf("%%", start + 2);
  if (close < 0 || close >= state.posMax) return false;
  // Nothing is shown. A comment over several lines takes their line breaks with it: a token keeps the count, so that
  // the lines of the text after it can be told (`linemarks.js`).
  if (!silent) {
    const lines = (state.src.slice(start, close + 2).match(/\n/g) || []).length;
    if (lines > 0) state.push("note62_comment", "", 0).meta = { lines };
  }
  state.pos = close + 2;
  return true;
}

export default function commentsPlugin(md) {
  md.block.ruler.before("paragraph", "note62_comment", commentBlock, {
    alt: ["paragraph", "reference", "blockquote", "list"],
  });
  md.inline.ruler.before("emphasis", "note62_comment", commentInline);
  md.renderer.rules.note62_comment = () => "";
}
