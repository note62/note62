// ```view blocks (docs/18): a table, a board or a calendar drawn as static HTML from data that Swift evaluated over
// the index (env.viewBlocks, found by the text of the block like env.taskViews). Notes are named by an index into
// the `notes` list of the data, never by a path in the page: a click is answered from what Swift supplied (app.js),
// so raw HTML in a note cannot make the page open anything it likes. Without data (no index, export of a page
// that was never shown) the block is a placeholder with the first line of its definition.

import { own, vaultURL } from "../util.js";
import { tasksBlockKey } from "./tasks.js";
import { formatNumber, formatTime } from "../hydrate.js";

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
const STATES = new Set(["open", "progress", "done", "cancelled", "postponed"]);

/** "N more not shown" in the plural form of the language: the host hands over `view.more.<category>` (CLDR: one, few,
 *  many, other) and the language of the templates (`pluralLocale`, which can differ from the locale of dates and
 *  numbers, `locale`); the category of the count comes from Intl.PluralRules. */
function moreText(labels, count) {
  let category = "other";
  try {
    category = new Intl.PluralRules(own(labels, "pluralLocale") || own(labels, "locale") || "en").select(count);
  } catch {
    // an unknown locale: the form for "other"
  }
  const text = own(labels, `view.more.${category}`) || own(labels, "view.more.other") || "%d more not shown";
  return text.replace("%d", formatNumber(count, labels));
}

export default function viewsPlugin(md) {
  md.renderer.rules.note62_view_block = (tokens, idx, _o, env) => {
    const tok = tokens[idx];
    const labels = (env && env.labels) || {};
    const label = (key, fallback) => esc(own(labels, key) || fallback);
    const key = tasksBlockKey(tok.content);
    const data = own(env && env.viewBlocks, key);
    const line = tok.attrGet("data-line");
    const lineAttr = line === null ? "" : ` data-line="${line}" data-line-end="${tok.attrGet("data-line-end")}"`;
    if (!data || typeof data !== "object") {
      const first = key.split("\n")[0] || "";
      return `<div class="view-block view-placeholder"${lineAttr}><p class="view-note-text">${label("view.placeholder", "View")}: <code>${esc(first)}</code></p></div>\n`;
    }
    const notes = Array.isArray(data.notes) ? data.notes : [];
    const link = (note, text, cls = "") => {
      const path = Number.isInteger(note) ? notes[note] : undefined;
      if (typeof path !== "string") return esc(text);
      return `<a class="view-note${cls}" href="${esc(vaultURL(path))}" data-view-note="${note}">${esc(text)}</a>`;
    };
    const kind = ["table", "kanban", "calendar"].includes(data.kind) ? data.kind : "error";
    let body;
    if (typeof data.error === "string" || kind === "error") {
      body = `<p class="view-error">${label("view.error", "Error in the view block")}: ${esc(data.error || "")}</p>`;
    } else if (kind === "table") {
      body = renderTable(data, link, label, labels);
    } else if (kind === "kanban") {
      body = renderKanban(data, link, label, labels);
    } else {
      body = renderCalendar(data, link, label, labels);
    }
    if (data.hidden > 0) {
      body += `<p class="view-more">${esc(moreText(labels, Number(data.hidden) || 0))}</p>`;
    }
    let head = "";
    if (kind !== "error") {
      const name = typeof data.name === "string" && data.name ? `<span class="view-name">${esc(data.name)}</span>` : "";
      head = `<div class="view-head">${name}<button type="button" class="view-open">${label("view.open", "Open as a view")}</button></div>`;
    }
    return `<div class="view-block view-${kind}" data-view-block="${esc(key)}"${lineAttr}>${head}${body}</div>\n`;
  };
}

const arr = (value) => (Array.isArray(value) ? value : []);

function renderTable(data, link, label, labels) {
  const columns = arr(data.columns);
  const width = Math.max(columns.length, 1);
  if (!Number(data.count)) return `<p class="view-empty">${label("view.empty", "No notes match")}</p>`;
  let html = `<table class="view-grid"><thead><tr>`;
  for (const c of columns) html += `<th${c && c.numeric ? ' class="num"' : ""}>${esc(c && c.label)}</th>`;
  html += `</tr></thead>`;
  const totals = (cells) =>
    `<tr class="view-totals">${columns.map((c, i) => `<td${c && c.numeric ? ' class="num"' : ""}>${esc(arr(cells)[i] ?? "")}</td>`).join("")}</tr>`;
  for (const group of arr(data.groups)) {
    html += `<tbody>`;
    if (typeof group.title === "string") {
      html += `<tr class="view-group"><th colspan="${width}">${esc(group.title)}<span class="view-count">${formatNumber(Number(group.count) || 0, labels)}</span></th></tr>`;
    }
    for (const row of arr(group.rows)) {
      const cells = arr(row.cells);
      html += `<tr>`;
      columns.forEach((c, i) => {
        const text = String(cells[i] ?? "");
        // Only the title column links to the note (and falls back to the title of the row); any other column,
        // the first one included, shows exactly what the index holds, an empty value too.
        const isTitle = c && c.label === "title";
        const inner = isTitle ? link(row.note, text || row.title) : esc(text);
        html += `<td${c && c.numeric ? ' class="num"' : ""}>${inner}</td>`;
      });
      html += `</tr>`;
    }
    if (group.totals && typeof group.title === "string") html += totals(group.totals);
    html += `</tbody>`;
  }
  if (data.totals) html += `<tfoot>${totals(data.totals)}</tfoot>`;
  return html + `</table>`;
}

/** The chip of a due date `YYYY-MM-DD[THH:MM[:SS]]`: the page reads `data-date` and `data-time` to word it and to mark it overdue. */
function dueChip(due) {
  const m = /^(\d{4}-\d{2}-\d{2})(?:T(\d{2}:\d{2}))?/.exec(String(due));
  const attrs = m ? ` data-date="${m[1]}"${m[2] ? ` data-time="${m[2]}"` : ""}` : "";
  return `<span class="chip chip-date"${attrs}>${esc(due)}</span>`;
}

function renderKanban(data, link, label, labels) {
  const lanes = arr(data.lanes);
  if (!lanes.length) return `<p class="view-empty">${label("view.empty", "No notes match")}</p>`;
  let html = `<div class="view-lanes">`;
  for (const lane of lanes) {
    const over = lane.over ? " over" : "";
    const limit = Number.isInteger(lane.limit) ? ` / ${formatNumber(lane.limit, labels)}` : "";
    html += `<section class="view-lane${over}"><h4>${esc(lane.title)}<span class="view-count">${formatNumber(Number(lane.count) || 0, labels)}${limit}</span></h4>`;
    for (const card of arr(lane.cards)) {
      const state = STATES.has(card.state) ? card.state : "";
      html += `<div class="view-card${state ? ` task-${state}` : ""}">`;
      if (state) html += `<span class="task-circle" data-state="${state}" aria-label="${esc(own(labels, "task." + state) || state)}"></span>`;
      html += link(card.note, card.title, " view-card-title");
      const chips = [];
      if (card.due) chips.push(dueChip(card.due));
      if (Number.isInteger(card.priority) && card.priority >= 1 && card.priority <= 3) {
        chips.push(`<span class="chip chip-priority p${card.priority}">${"!".repeat(card.priority)}</span>`);
      }
      for (const tag of arr(card.tags)) chips.push(`<span class="chip chip-tag">#${esc(tag)}</span>`);
      if (chips.length) html += `<div class="view-chips">${chips.join(" ")}</div>`;
      html += `</div>`;
    }
    html += `</section>`;
  }
  return html + `</div>`;
}

function renderEntry(entry, link, labels) {
  const state = STATES.has(entry.state) ? entry.state : "open";
  const time = entry.time ? `<span class="view-time">${esc(formatTime(entry.time, labels))}</span> ` : "";
  const mark = Number.isInteger(entry.priority) && entry.priority >= 1 && entry.priority <= 3 ? ` <span class="chip chip-priority p${entry.priority}">${"!".repeat(entry.priority)}</span>` : "";
  return (
    `<li class="view-entry task-${state}${entry.preview ? " preview" : ""}">` +
    `<span class="task-circle" data-state="${state}" aria-label="${esc(own(labels, "task." + state) || state)}"></span>` +
    `${time}${link(entry.note, entry.text)}${mark}</li>`
  );
}

function renderCalendar(data, link, label, labels) {
  let html = `<div class="view-calendar-title">${esc(data.title || "")}</div><div class="view-days">`;
  for (const name of arr(data.weekdays)) html += `<div class="view-weekday">${esc(name)}</div>`;
  for (const day of arr(data.days)) {
    const cls = `view-day${day.today ? " today" : ""}${day.outside ? " outside" : ""}`;
    const number = Number.isInteger(day.note) ? link(day.note, formatNumber(day.number, labels), " view-daily") : esc(formatNumber(day.number, labels));
    html += `<div class="${cls}" data-date="${esc(day.date)}"><div class="view-daynum">${number}</div>`;
    const entries = arr(day.entries);
    if (entries.length) html += `<ul>${entries.map((e) => renderEntry(e, link, labels)).join("")}</ul>`;
    html += `</div>`;
  }
  html += `</div>`;
  const undated = arr(data.undated);
  if (undated.length) {
    html += `<div class="view-undated"><h4>${label("view.undated", "Undated")}</h4><ul>${undated.map((e) => renderEntry(e, link, labels)).join("")}</ul></div>`;
  }
  return html;
}
