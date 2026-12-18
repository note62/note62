// Types and formats of table columns (docs/22 "Typy a formáty", "Limit velikosti"): the lines of the `<!-- table`
// comment right above the table say, per column, what the cells are (`number`, `money(CZK)`, `percent`, `date`,
// `bool`). Nothing is inferred from the cells: a column without a type is text.
//
// This is the part that needs no locale. The cell keeps the text as it is written and gets `data-n62-*` attributes with
// the value in machine form; `hydrate.js` writes it as the locale does (`1 234,50 Kč`). A value that cannot be read gets
// the class `n62-unreadable` (the text stays as written). `bool` is drawn here (no text, no locale). The table shows at most
// LIMIT_ROWS rows and LIMIT_COLS columns; the notices (too many lines of directives, rows left out) are empty paragraphs with
// data attributes, the text is written by the page with the labels.

import { items } from "./tablewidths.js";
import { displayText } from "./wikilinks.js";
import { lineSort, lineSummary, sortOrder, summarize, summaryUsable } from "./tablecalc.js";

export const LIMIT_ROWS = 1000;
export const LIMIT_COLS = 100;

const DECIMAL = /^-?\d+(?:\.\d+)?$/;
const COMMA_DECIMAL = /^-?\d+(?:,\d+)?$/;
const TRUE_WORDS = new Set(["1", "t", "y", "yes", "true"]);

/** The first valid type of a directive line as `{ type, digits, currency }`, or null. An invalid item is skipped. */
export function lineType(line) {
  for (const item of items(line)) {
    const m = /^([a-z]+)(?:\(([^()]*)\))?$/i.exec(item);
    if (!m) continue;
    const name = m[1].toLowerCase();
    const args = m[2] === undefined ? null : m[2].split(",").map((a) => a.trim());
    const digits = (a) => (/^\d{1,2}$/.test(a) ? Number(a) : undefined);
    if (name === "date" || name === "bool") {
      if (!args) return { type: name };
    } else if (name === "number") {
      if (!args) return { type: "number" };
      if (args.length === 1 && args[0].toLowerCase() === "raw") return { type: "number", raw: true };
      if (args.length === 1 && digits(args[0]) !== undefined) return { type: "number", digits: digits(args[0]) };
    } else if (name === "percent") {
      if (!args) return { type: "percent" };
      if (args.length === 1 && digits(args[0]) !== undefined) return { type: "percent", digits: digits(args[0]) };
    } else if (name === "money" && args && args.length >= 1 && args.length <= 2 && /^[a-z]{3}$/i.test(args[0])) {
      const currency = args[0].toUpperCase();
      if (args.length === 1) return { type: "money", currency };
      if (digits(args[1]) !== undefined) return { type: "money", currency, digits: digits(args[1]) };
    }
  }
  return null;
}

/** A calendar date and an optional time `YYYY-MM-DD[ T]HH:MM`; a zone after the time is ignored. Null when it is not one. */
function readDate(text) {
  const m = /^(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{2}):(\d{2})(?:Z|[+-]\d{2}(?::?\d{2})?)?)?$/.exec(text);
  if (!m) return null;
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  const day = new Date(Date.UTC(y, mo - 1, d));
  if (mo < 1 || mo > 12 || day.getUTCFullYear() !== y || day.getUTCMonth() !== mo - 1 || day.getUTCDate() !== d) return null;
  if (m[4] !== undefined && (Number(m[4]) > 23 || Number(m[5]) > 59)) return null;
  return { date: `${m[1]}-${m[2]}-${m[3]}`, time: m[4] === undefined ? "" : `${m[4]}:${m[5]}` };
}

/**
 * The machine form of a cell of a typed column: `{ value, time? }`, `{ empty: true }` (an empty cell is not an error)
 * or `{ bad: true }`. `text` is the text of the cell, trimmed.
 */
export function readValue(spec, text, comma = false) {
  if (text === "") return { empty: true };
  // `decimal: ,` (a table from a CSV file): the comma is the decimal separator, the point is not accepted
  const point = (t) => (comma ? t.replace(",", ".") : t);
  const decimal = comma ? COMMA_DECIMAL : DECIMAL;
  switch (spec.type) {
    case "number":
    case "money":
      return decimal.test(text) ? { value: point(text) } : { bad: true };
    case "percent": {
      const m = (comma ? /^(-?\d+(?:,\d+)?)\s?%?$/ : /^(-?\d+(?:\.\d+)?)\s?%?$/).exec(text);
      return m ? { value: point(m[1]) } : { bad: true };
    }
    case "date": {
      const d = readDate(text);
      return d ? { value: d.date, time: d.time } : { bad: true };
    }
    default:
      return { bad: true };
  }
}

/** `bool`: yes for `1 t y yes true` (any case), everything else is no. */
export function readBool(text) {
  return TRUE_WORDS.has(text.trim().toLowerCase());
}

/** The text of an inline token if the cell holds nothing but text, else null (a link, emphasis or code is more than a value). */
function plainText(inline) {
  const children = inline.children || [];
  let text = "";
  for (const child of children) {
    // `text_special` is an escaped character (`1234\,5`): the CSV table escapes all punctuation
    if (child.type !== "text" && child.type !== "text_special") return null;
    text += child.content;
  }
  return text.trim();
}

function applyCell(open, inline, spec, comma) {
  if (spec.type === "bool") {
    // a glyph, not a drawn box: it is text, so the export to Word and copying keep it
    const checked = readBool(plainTextOrAny(inline));
    const html = `<span class="n62-bool" role="checkbox" aria-checked="${checked}">${checked ? "\u2611" : "\u2610"}</span>`;
    const token = new inline.constructor("html_inline", "", 0);
    token.content = html;
    inline.children = [token];
    open.attrJoin("class", "n62-bool-cell");
    return;
  }
  const text = plainText(inline);
  const read = text === null ? { bad: true } : readValue(spec, text, comma);
  if (read.empty) return;
  if (read.bad) {
    open.attrJoin("class", "n62-unreadable");
    open.attrSet("data-n62-bad", spec.type);
    return;
  }
  open.attrSet("data-n62-type", spec.type);
  open.attrSet("data-n62-value", read.value);
  if (read.time) open.attrSet("data-n62-time", read.time);
  if (spec.raw) open.attrSet("data-n62-digits", "raw");
  else if (spec.digits !== undefined) open.attrSet("data-n62-digits", String(spec.digits));
  if (spec.currency) open.attrSet("data-n62-currency", spec.currency);
}

/** For `bool` a cell with more than a value is "no": the text of the cell as written. */
function plainTextOrAny(inline) {
  return (inline.children || []).map((c) => (c.type === "text" || c.type === "text_special" ? c.content : "\u0000")).join("");
}

/** The text a reader sees in a cell with formatting or links (the markup itself must not decide the order). */
function visibleText(inline) {
  let text = "";
  for (const child of inline.children || []) {
    switch (child.type) {
      case "text":
      case "text_special":
      case "code_inline":
      case "math_inline":
      case "image": // its content is the alt text
        text += child.content;
        break;
      case "softbreak":
      case "hardbreak":
        text += " ";
        break;
      case "note62_wikilink": // the alias, else the name, as the link shows it
        text += displayText(child.meta);
        break;
      case "note62_tag":
        text += `#${child.content}`;
        break;
      default: // markup (emphasis, link brackets), HTML, embeds and footnote marks show no text of their own
    }
  }
  return text.trim();
}

/** What a cell holds, for sorting and the summary (`spec` is null for a text column); read before `applyCell` rewrites it. */
function cellInfo(spec, inline, comma) {
  const raw = (inline.content || "").trim();
  if (spec && spec.type === "bool") return { kind: raw === "" ? "empty" : "ok", checked: readBool(plainTextOrAny(inline)) };
  const text = plainText(inline);
  if (!spec) return raw === "" ? { kind: "empty" } : { kind: "ok", text: text === null ? visibleText(inline) : text };
  const read = text === null ? { bad: true } : readValue(spec, text, comma);
  if (read.empty) return { kind: "empty" };
  if (read.bad) return { kind: "bad" };
  return { kind: "ok", value: read.value, time: read.time };
}

/** Replaces the tokens `from..to` (inclusive) by `list`, in place and without spreading a long list into a call. */
function replaceRange(tokens, from, to, list) {
  const tail = tokens.slice(to + 1);
  tokens.length = from;
  for (const t of list) tokens.push(t);
  for (const t of tail) tokens.push(t);
}

/** The `<tfoot>` tokens of the summary row, or null when no column has a usable function. */
function summaryTokens(Token, columns, specs, summaries, grid, align) {
  const cells = [];
  let any = false;
  for (let col = 0; col < columns; col++) {
    const fn = summaries[col];
    const spec = specs[col] || null;
    const td = new Token("td_open", "td", 1);
    if (align[col]) td.attrSet("style", align[col]);
    const inline = new Token("inline", "", 0);
    inline.children = [];
    if (fn && summaryUsable(fn, spec)) {
      any = true;
      const result = summarize(fn, spec, grid.map((row) => row[col]));
      if (result) {
        const numeric = result.type === "number" || result.type === "money" || result.type === "percent";
        if (numeric) td.attrJoin("class", "n62-num");
        let attrs = `data-n62-type="${result.type}" data-n62-value="${result.value}"`;
        if (result.time) attrs += ` data-n62-time="${result.time}"`;
        const digits = result.digits !== undefined ? result.digits : spec.raw ? "raw" : spec.digits;
        if (digits !== undefined) attrs += ` data-n62-digits="${digits}"`;
        if (spec && spec.currency) attrs += ` data-n62-currency="${spec.currency}"`;
        const html = new Token("html_inline", "", 0);
        html.content = `<span class="n62-summary-fn" data-n62-summary="${fn}"></span> <span ${attrs}></span>`;
        inline.children.push(html);
      }
    }
    cells.push(td, inline, new Token("td_close", "td", -1));
  }
  if (!any) return null;
  return [new Token("tfoot_open", "tfoot", 1), new Token("tr_open", "tr", 1), ...cells, new Token("tr_close", "tr", -1), new Token("tfoot_close", "tfoot", -1)];
}

/** The directive lines of the comment that is the HTML block token right before the table at `index`, or null. */
function directiveBefore(tokens, index) {
  const open = tokens[index];
  const prev = tokens[index - 1];
  if (!prev || prev.type !== "html_block" || !prev.map || !open.map || prev.map[1] !== open.map[0]) return null;
  const lines = prev.content.trim().split("\n").map((l) => l.trim());
  if (lines.length < 3 || !/^<!--\s+table(\s|$)/i.test(lines[0]) || lines[lines.length - 1] !== "-->") return null;
  return lines.slice(1, -1);
}

function tableEnd(tokens, index) {
  let depth = 0;
  for (let i = index; i < tokens.length; i++) {
    depth += tokens[i].nesting;
    if (depth === 0) return i;
  }
  return tokens.length - 1;
}

/** Cuts the table to the limits; returns `{ rows, cols }` totals when something was left out, else null. */
function limitTable(tokens, open, close) {
  let rows = 0;
  let cols = 0;
  let inBody = false;
  let col = 0;
  const drop = new Set();
  let skipRow = false;
  const clip = [];
  const busy = []; // per column: rows still to go of a cell above that spans down
  for (let i = open; i <= close; i++) {
    const t = tokens[i];
    if (t.type === "tbody_open") inBody = true;
    else if (t.type === "tbody_close") inBody = false;
    else if (t.type === "tr_open") {
      col = 0;
      skipRow = false;
      if (inBody) {
        rows++;
        if (rows > LIMIT_ROWS) {
          skipRow = true;
          drop.add(i);
        }
      }
    } else if (t.type === "tr_close") {
      cols = Math.max(cols, col);
      if (skipRow) drop.add(i);
      skipRow = false;
      for (let c = 0; c < busy.length; c++) if (busy[c] > 0) busy[c]--; // a cell that spans down covers the column one row less
    } else if (t.type === "th_open" || t.type === "td_open") {
      while (busy[col] > 0) col++;
      const span = Number(t.attrGet("colspan")) || 1;
      const rowspan = Number(t.attrGet("rowspan")) || 1;
      const hidden = skipRow || col >= LIMIT_COLS;
      if (rowspan > 1) for (let c = col; c < col + span; c++) busy[c] = rowspan;
      if (!hidden && col + span > LIMIT_COLS) clip.push([t, LIMIT_COLS - col]); // a merged cell that crosses the limit
      col += span;
      if (hidden) {
        drop.add(i);
        for (let j = i + 1; j <= close; j++) {
          drop.add(j);
          if (tokens[j].type === "th_close" || tokens[j].type === "td_close") break;
        }
      }
    } else if (skipRow) drop.add(i);
  }
  if (rows <= LIMIT_ROWS && cols <= LIMIT_COLS) return null;
  for (const [cell, span] of clip) {
    if (span > 1) cell.attrSet("colspan", String(span));
    else cell.attrs = (cell.attrs || []).filter(([name]) => name !== "colspan");
  }
  for (let i = close; i >= open; i--) if (drop.has(i)) tokens.splice(i, 1);
  return { rows, cols };
}

/** Number of columns: the cells (with colspan) of the first row. */
function firstRowColumns(tokens, from, to) {
  let n = 0;
  let started = false;
  for (let i = from; i <= to; i++) {
    const t = tokens[i];
    if (t.type === "tr_open") {
      if (started) break;
      started = true;
    } else if (t.type === "th_open" || t.type === "td_open") n += Number(t.attrGet("colspan")) || 1;
  }
  return n;
}

/** Whether the first line of the comment declares `decimal: ,` (docs/22: for the whole file, used only for a CSV file). */
function declaresComma(comment) {
  const first = comment.content.trim().split("\n")[0];
  return /^<!--\s+table(?:\s.*)?\sdecimal:\s*,(?:\s|$)/i.test(first + " ");
}

function typeTables(state) {
  const tokens = state.tokens;
  // an embedded CSV file has `env.csv`; a CSV file shown as a tab is a table of the note path `….csv`
  const csv = !!(state.env && (state.env.csv || /\.csv$/i.test(String(state.env.notePath || ""))));
  for (let i = 0; i < tokens.length; i++) {
    if (tokens[i].type !== "table_open") continue;
    const open = tokens[i];
    let close = tableEnd(tokens, i);
    const directive = directiveBefore(tokens, i);
    const comma = csv && directive !== null && declaresComma(tokens[i - 1]);
    const hasRowspan = tokens.slice(i, close).some((t) => t.type === "td_open" && t.attrGet("rowspan") !== null);
    const columns = firstRowColumns(tokens, i, close);
    if (directive) {
      const specs = directive.map((line) => lineType(line));
      if (columns && directive.length > columns) {
        const comment = tokens[i - 1];
        comment.meta = { ...(comment.meta || {}), n62Notice: "extra" };
      }
      // sorting and the summary: columns over the limit have no directives (docs/22 "Limit velikosti")
      const reach = Math.min(columns, LIMIT_COLS);
      const sorts = [];
      const summaries = [];
      for (let c = 0; c < Math.min(directive.length, reach); c++) {
        const sort = lineSort(directive[c]);
        if (sort) sorts.push({ col: c, desc: sort.desc, priority: sort.priority, spec: specs[c] });
        summaries[c] = lineSummary(directive[c]);
      }
      sorts.sort((x, y) => x.priority - y.priority || x.col - y.col);
      const calc = sorts.length > 0 || summaries.some((fn) => fn);
      if (!hasRowspan && (calc || specs.some((s) => s))) {
        let inBody = false;
        let col = 0;
        let row = null;
        const rows = [];
        const align = [];
        for (let j = i; j < close; j++) {
          const t = tokens[j];
          if (t.type === "tbody_open") inBody = true;
          else if (t.type === "tr_open") {
            col = 0;
            if (inBody) rows.push((row = { from: j, to: j, cells: [] }));
          } else if (t.type === "tr_close") {
            if (row) row.to = j;
            row = null;
          } else if (t.type === "th_open" || t.type === "td_open") {
            const spec = specs[col];
            const body = t.type === "td_open" && inBody && tokens[j + 1] && tokens[j + 1].type === "inline";
            if (t.type === "th_open" && t.attrGet("style") && col < reach) align[col] = t.attrGet("style");
            if (body && row && calc && col < reach) row.cells[col] = cellInfo(spec || null, tokens[j + 1], comma);
            if (spec && columns && col < columns) {
              if (body) applyCell(t, tokens[j + 1], spec, comma);
              else if (spec.type === "number" || spec.type === "money" || spec.type === "percent") t.attrJoin("class", "n62-num");
              if (t.type === "td_open" && (spec.type === "number" || spec.type === "money" || spec.type === "percent")) t.attrJoin("class", "n62-num");
            }
            col += Number(t.attrGet("colspan")) || 1;
          }
        }
        if (sorts.length && rows.length > 1) {
          const groups = rows.map((r) => tokens.slice(r.from, r.to + 1));
          const sorted = [];
          for (const k of sortOrder(rows, sorts)) for (const t of groups[k]) sorted.push(t);
          replaceRange(tokens, rows[0].from, rows[rows.length - 1].to, sorted);
        }
        if (summaries.some((fn) => fn)) {
          const foot = summaryTokens(open.constructor, reach, specs, summaries, rows.map((r) => r.cells), align);
          if (foot) {
            const end = tableEnd(tokens, i);
            replaceRange(tokens, end, end - 1, foot);
          }
        }
      }
    }
    close = tableEnd(tokens, i);
    const cut = limitTable(tokens, i, close);
    if (cut) {
      const end = tableEnd(tokens, i);
      tokens[end].meta = { ...(tokens[end].meta || {}), n62Limit: cut };
      const group = tokens.slice(i).find((t) => t.type === "table_colgroup");
      if (group && group.meta.widths.length > LIMIT_COLS) {
        const kept = group.meta.widths.slice(0, LIMIT_COLS);
        const total = kept.reduce((a, b) => a + b, 0);
        group.meta.widths = kept.map((w) => Math.round((w / total) * 1000) / 10);
      }
    }
  }
}

export default function tableTypesPlugin(md) {
  md.core.ruler.after("inline", "note62_table_types", typeTables);
  const htmlBlock = md.renderer.rules.html_block || ((tokens, i) => tokens[i].content);
  md.renderer.rules.html_block = (tokens, i, options, env, self) => {
    const html = htmlBlock(tokens, i, options, env, self);
    const notice = tokens[i].meta && tokens[i].meta.n62Notice;
    return notice ? `${html}<p class="n62-table-notice" data-n62-notice="${notice}"></p>\n` : html;
  };
  const tableClose = md.renderer.rules.table_close || ((tokens, i, options, env, self) => self.renderToken(tokens, i, options));
  md.renderer.rules.table_close = (tokens, i, options, env, self) => {
    const html = tableClose(tokens, i, options, env, self);
    const cut = tokens[i].meta && tokens[i].meta.n62Limit;
    return cut ? `${html}<p class="n62-table-notice" data-n62-notice="limit" data-n62-rows="${cut.rows}" data-n62-cols="${cut.cols}"></p>\n` : html;
  };
}
