// Recommended column widths of a table (docs/02 "Tabulky", docs/22 "Šířka sloupců"): the `width(n)` item in the
// `<!-- table` comment right above the table. `width(1)` and `width(2)` are 1 : 2; columns without `width` get 1 when at
// least one column has it. The separator row does not decide the widths; without `width` the layout is automatic.
// The widths are percentages on <col> in a <colgroup>, so the browser still treats them as a hint: a narrow window
// shrinks the columns in the same ratio and the cells wrap.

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

/** Items of one directive line, split at commas outside parentheses. */
function items(line) {
  const out = [];
  let depth = 0;
  let item = "";
  for (const ch of line) {
    if (ch === "(") depth++;
    else if (ch === ")" && depth > 0) depth--;
    if (ch === "," && depth === 0) {
      out.push(item.trim());
      item = "";
    } else item += ch;
  }
  out.push(item.trim());
  return out;
}

/** The first valid `width(n)` of a directive line (n > 0), or null. An invalid one is skipped. */
export function lineWidth(line) {
  for (const item of items(line)) {
    const m = /^width\(\s*(\d+(?:\.\d+)?)\s*\)$/i.exec(item);
    if (m && Number(m[1]) > 0) return Number(m[1]);
  }
  return null;
}

/** Directive lines (one per column) of the `<!-- table` comment ending at the line before `start`, or null. */
function directiveLines(state, start) {
  const text = (n) => state.src.slice(state.bMarks[n] + state.tShift[n], state.eMarks[n]).trim();
  if (start < 1 || text(start - 1) !== "-->") return null;
  for (let n = start - 2; n >= 0; n--) {
    const line = text(n);
    if (/^<!--\s+table(\s|$)/i.test(line)) return line.includes("-->") ? null : lines(state, n + 1, start - 1, text);
    if (line.includes("-->") || line.includes("<!--")) return null;
  }
  return null;
}

function lines(state, from, to, text) {
  const out = [];
  for (let n = from; n < to; n++) out.push(text(n));
  return out;
}

/** Percentages for `count` columns from the directive lines, or null when no column has a `width`. */
export function columnWidths(directive, count) {
  const parts = [];
  for (let i = 0; i < count; i++) parts.push(directive[i] === undefined ? null : lineWidth(directive[i]));
  if (count < 1 || parts.every((w) => w === null)) return null;
  const shares = parts.map((w) => w ?? 1);
  const total = shares.reduce((a, b) => a + b, 0);
  return shares.map((n) => Math.round((n / total) * 1000) / 10);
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
      const directive = directiveLines(state, start);
      if (!directive) return true;
      const line = state.src.slice(state.bMarks[sep.map[0]] + state.tShift[sep.map[0]], state.eMarks[sep.map[0]]);
      const widths = columnWidths(directive, separatorCells(line).length);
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
