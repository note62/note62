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
  // Nothing is emitted: the comment is invisible. When it opens a paragraph and spans lines, the text that is shown
  // starts on a later source line; the paragraph learns how many (see `commentsPlugin`).
  if (!silent && state.pending === "" && state.tokens.length === 0) {
    const lines = (state.src.slice(start, close + 2).match(/\n/g) || []).length;
    if (lines > 0) state.tokens.skippedLines = (state.tokens.skippedLines || 0) + lines;
  }
  state.pos = close + 2;
  return true;
}

export default function commentsPlugin(md) {
  md.block.ruler.before("paragraph", "note62_comment", commentBlock, {
    alt: ["paragraph", "reference", "blockquote", "list"],
  });
  md.inline.ruler.before("emphasis", "note62_comment", commentInline);
  // a paragraph that starts with a comment over several lines shows its text from a later line
  md.core.ruler.after("inline", "note62_comment_lines", (state) => {
    const t = state.tokens;
    for (let i = 1; i < t.length; i++) {
      const skipped = t[i].type === "inline" && t[i].children ? t[i].children.skippedLines : 0;
      if (skipped > 0 && t[i - 1].type === "paragraph_open" && t[i - 1].map) {
        t[i - 1].map = [Math.min(t[i - 1].map[0] + skipped, t[i - 1].map[1] - 1), t[i - 1].map[1]];
      }
    }
  });
}
