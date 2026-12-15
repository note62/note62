// Recommended column widths of a table (docs/02 "Tabulky"): the ratio of the cells of the separator row, counted in
// characters (dashes and alignment colons), as in Pandoc pipe tables. `|---|------|` is 1 : 2. Equal cells keep the
// automatic layout. The widths are percentages on <col> in a <colgroup>, so the browser still treats them as a hint:
// a narrow window shrinks the columns in the same ratio and the cells wrap.

/** Cells of the separator line (a leading and a trailing `|` are optional, `\|` is no boundary). */
export function separatorCells(line) {
  const cells = [];
  let cell = "";
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (ch === "\\" && line[i + 1] === "|") {
      cell += "\\|";
      i++;
    } else if (ch === "|") {
      cells.push(cell);
      cell = "";
    } else cell += ch;
  }
  cells.push(cell);
  const trimmed = cells.map((c) => c.trim());
  if (trimmed[0] === "") trimmed.shift();
  if (trimmed.length && trimmed[trimmed.length - 1] === "") trimmed.pop();
  return trimmed;
}

/** Percentages for the columns, or null when the cells of the separator row are equally long. */
export function columnWidths(line) {
  // a trailing `+` (multimd: the cell wraps) is not a part of the width
  const lengths = separatorCells(line).map((c) => c.replace(/\+$/, "").length);
  if (lengths.length < 2 || lengths.every((n) => n === lengths[0])) return null;
  const total = lengths.reduce((a, b) => a + b, 0);
  return lengths.map((n) => Math.round((n / total) * 1000) / 10);
}

export default function tableWidthsPlugin(md) {
  const rules = md.block.ruler.__rules__;
  const idx = md.block.ruler.__find__("table");
  if (idx < 0) return;
  const original = rules[idx].fn;
  const alt = rules[idx].alt;
  md.block.ruler.at(
    "table",
    (state, start, end, silent) => {
      const before = state.tokens.length;
      if (!original(state, start, end, silent)) return false;
      if (silent) return true;
      const open = state.tokens[before];
      const sep = open && open.type === "table_open" && open.meta && open.meta.sep;
      if (!sep || !sep.map) return true;
      const line = state.src.slice(state.bMarks[sep.map[0]] + state.tShift[sep.map[0]], state.eMarks[sep.map[0]]);
      const widths = columnWidths(line);
      if (!widths) return true;
      const token = new state.Token("table_colgroup", "colgroup", 0);
      token.meta = { widths };
      let at = before + 1;
      if (state.tokens[at] && state.tokens[at].type === "caption_open") {
        while (state.tokens[at].type !== "caption_close") at++;
        at++;
      }
      state.tokens.splice(at, 0, token);
      open.attrJoin("class", "n62-col-widths");
      return true;
    },
    { alt },
  );
  md.renderer.rules.table_colgroup = (tokens, i) =>
    "<colgroup>\n" + tokens[i].meta.widths.map((w) => `<col style="width:${w}%">\n`).join("") + "</colgroup>\n";
}
