// Tasks (docs/07): list items starting with `[ ] [@] [x] [-] [~]` become clickable circles.
// The circle is a <button>; a click is sent to Swift together with the source line (data-line
// of the list item), Swift edits the file and the preview re-renders. Tokens (date, priority,
// repeat, done) are highlighted as chips; the grammar follows docs/07 (edge cases covered by tests).

import { own, vaultURL } from "../util.js";
import { tokenRegExp } from "../task-grammar.js";
import { cutToken, inheritSegs, segsOf } from "./srcpos.js";

const STATES = { " ": "open", "@": "progress", x: "done", X: "done", "-": "cancelled", "~": "postponed" };

// token boundaries live in task-grammar.json, shared with the Swift side (TaskEditing)
const DATE = tokenRegExp("date");
const PRIORITY = tokenRegExp("priority");
const REPEAT = tokenRegExp("repeat");
const DONE = tokenRegExp("done");
const TASK_STATE = tokenRegExp("taskState", "^");

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** Splits text into [{text}|{html}] pieces (`at`: where each starts in the text); only the first date counts, further ones stay text. */
export function decorateTaskText(text, state = { dateSeen: false }) {
  const pieces = [];
  let rest = text;
  const at = () => text.length - rest.length;
  for (;;) {
    let best = null;
    for (const [kind, re] of [["date", DATE], ["priority", PRIORITY], ["repeat", REPEAT], ["done", DONE]]) {
      if (kind === "date" && state.dateSeen) continue;
      const m = re.exec(rest);
      if (m && (!best || m.index < best.m.index)) best = { kind, m };
    }
    if (!best) break;
    const { kind, m } = best;
    if (m.index > 0) pieces.push({ text: rest.slice(0, m.index), at: at() });
    const chipAt = at() + m.index;
    if (kind === "date") {
      state.dateSeen = true;
      const time = m[2] ? " " + (m[2].length === 4 ? "0" + m[2] : m[2]) : "";
      const clock = time ? ` data-time="${time.trim()}"` : "";
      pieces.push({ html: `<span class="chip chip-date" data-date="${m[1]}"${clock}>${m[1]}${time}</span>`, at: chipAt });
    } else if (kind === "priority") {
      pieces.push({ html: `<span class="chip chip-priority p${m[1].length}">${m[1]}</span>`, at: chipAt });
    } else if (kind === "repeat") {
      // the written token stays in `data-repeat`: hydration words it in the language of the app when it has the labels
      pieces.push({ html: `<span class="chip chip-repeat" data-repeat="${esc(m[0])}">${esc(m[0])}</span>`, at: chipAt });
    } else {
      pieces.push({ html: `<span class="chip chip-done" data-date="${m[1]}">${m[1]}</span>`, at: chipAt });
    }
    rest = rest.slice(m.index + m[0].length);
  }
  if (rest) pieces.push({ text: rest, at: at() });
  return pieces;
}

export default function tasksPlugin(md) {
  md.core.ruler.push("note62_tasks", (state) => {
    const t = state.tokens;
    const labels = (state.env && state.env.labels) || {};
    for (let i = 0; i < t.length; i++) {
      if (t[i].type !== "list_item_open") continue;
      // first inline of the item (tight: paragraph is hidden but present)
      let j = i + 1;
      if (!t[j] || t[j].type !== "paragraph_open") continue;
      const inl = t[j + 1];
      if (!inl || inl.type !== "inline" || !inl.children || !inl.children.length) continue;
      const first = inl.children[0];
      // the marker is written as such: `\[x\]` is text that shows its brackets, not a task
      const m = first.type === "text" && TASK_STATE.exec(inl.content) ? TASK_STATE.exec(first.content) : null;
      if (!m) continue;
      const state_ = STATES[m[1]];
      t[i].attrJoin("class", `task task-${state_}`);
      t[i].attrSet("data-task", state_);

      const written = first.content.length;
      first.content = first.content.slice(m[0].length).replace(/^ +/, "");
      cutToken(first, written - first.content.length, written);
      const label = own(labels, "task." + state_) || state_;
      const button = new state.Token("html_inline", "", 0);
      button.meta = { generated: true }; // not user HTML: the block splitter (segments.js) skips it
      button.content = `<button type="button" class="task-circle" data-state="${state_}" aria-label="${esc(label)}"></button>`;

      // highlight tokens in plain text children (never in code / links)
      const out = [button];
      const seen = { dateSeen: false }; // "first date wins" holds for the whole task, across **bold**, links, ...
      for (const child of inl.children) {
        if (child.type !== "text") {
          out.push(child);
          continue;
        }
        for (const piece of decorateTaskText(child.content, seen)) {
          const tok = new state.Token(piece.html ? "html_inline" : "text", "", 0);
          tok.content = piece.html || piece.text;
          if (piece.html) {
            // a chip is where the text it was made of starts
            tok.meta = { generated: true };
            const from = sourceStart(child, piece.at);
            if (from !== undefined) tok.note62At = from;
          } else inheritSegs(tok, child, piece.at, piece.at + piece.text.length);
          out.push(tok);
        }
      }
      inl.children = out;
    }
  });

  // ```tasks blocks: rendered from data supplied by Swift (env.taskViews), placeholder otherwise. The data is found
  // by the text of the block (tasksBlockKey), or, for the simple form, by the name of the view.
  md.renderer.rules.note62_tasks_block = (tokens, idx, _o, env) => {
    const tok = tokens[idx];
    const view = (/^\s*view:\s*([\w-]+)/m.exec(tok.content) || [])[1] || "";
    const labels = (env && env.labels) || {};
    const key = tasksBlockKey(tok.content);
    const keyed = own(env && env.taskViews, key);
    const found = keyed ?? own(env && env.taskViews, view);
    const refKey = keyed !== undefined ? key : view;
    const data = Array.isArray(found) ? { items: found } : found;
    let body;
    if (data && typeof data.error === "string") {
      body = `<p class="tasks-error">${esc(own(labels, "tasksError") || "Error")}: ${esc(data.error)}</p>`;
    } else if (data && Array.isArray(data.items)) {
      body = data.items.length ? renderTaskItems(data.items, labels, refKey) : `<p class="tasks-empty">${esc(own(labels, "tasksEmpty") || "No tasks")}</p>`;
    } else {
      body = `<p class="tasks-empty">${esc(own(labels, "tasksPlaceholder") || "Task view")}: <code>${esc(view || tok.content.trim())}</code></p>`;
    }
    return `<div class="tasks-block" data-view="${esc(view)}"${lineAttrs(tok)}>${body}</div>\n`;
  };

  function renderTaskItems(items, labels, refKey) {
    let html = "";
    let group = null;
    for (const [index, it] of items.entries()) {
      const heading = typeof it.group === "string" ? it.group : "";
      if (group === null || heading !== group) {
        if (group !== null) html += "</ul>";
        if (heading) html += `<div class="tasks-group">${esc(heading)}</div>`;
        html += `<ul class="tasks-view">`;
        group = heading;
      }
      html += renderTaskItem(it, labels, refKey, index);
    }
    return html + "</ul>";
  }
}

/** Where in the source the character `at` of the content of a text token comes from. */
function sourceStart(token, at) {
  const seg = segsOf(token).find((candidate) => candidate.c <= at && at < candidate.c + candidate.n);
  return seg ? (seg.a ? seg.s : seg.s + (at - seg.c)) : undefined;
}

const STATE_NAMES = new Set(["open", "progress", "done", "cancelled", "postponed"]);

function renderTaskItem(it, labels, refKey, index) {
  const state = STATE_NAMES.has(it.state) ? it.state : "open";
  const editable = typeof it.path === "string" && Number.isInteger(it.line) && it.line >= 0;
  const target = editable
    ? ` data-task-block="${esc(refKey)}" data-task-index="${index}"`
    : "";
  let html = `<li class="task task-${state}" data-task="${state}"${target}>`;
  html += `<button type="button" class="task-circle" data-state="${state}" aria-label="${esc(it.label || own(labels, "task." + state) || state)}"></button>`;
  html += `<span class="task-text">${esc(it.text)}</span>`;
  if (it.due) {
    // `data-date` and `data-time` are what hydration recomputes the overdue mark from; without it the mark would vanish.
    const day = /^\d{4}-\d{2}-\d{2}/.exec(String(it.due));
    const clock = /^\d{4}-\d{2}-\d{2} (\d{2}:\d{2})/.exec(String(it.due));
    const attr = (day ? ` data-date="${day[0]}"` : "") + (clock ? ` data-time="${clock[1]}"` : "");
    html += ` <span class="chip chip-date${it.overdue ? " overdue" : ""}"${attr}>${esc(it.due)}</span>`;
  }
  if (Number.isInteger(it.priority) && it.priority >= 1 && it.priority <= 3) {
    html += ` <span class="chip chip-priority p${it.priority}">${"!".repeat(it.priority)}</span>`;
  }
  if (it.repeat) html += ` <span class="chip chip-repeat">${esc(it.repeat)}</span>`;
  if (typeof it.subtasks === "string" && it.subtasks) html += ` <span class="chip chip-subtasks">${esc(it.subtasks)}</span>`;
  if (editable) {
    html += ` <a class="wikilink task-note" href="${esc(vaultURL(it.path))}" data-target="${esc(it.path)}" data-path="${esc(it.path)}" data-fragment="" data-task-line="${it.line}">${esc(it.note || it.path)}</a>`;
  }
  return html + "</li>";
}

/** The key of a ```tasks block in `env.taskViews`: its non-empty lines, trimmed, joined by a line feed. */
export function tasksBlockKey(content) {
  return String(content)
    .split(/\r\n|\n|\r/)
    .map((line) => line.trim())
    .filter((line) => line !== "")
    .join("\n");
}

function lineAttrs(tok) {
  const a = tok.attrGet("data-line");
  return a === null ? "" : ` data-line="${a}" data-line-end="${tok.attrGet("data-line-end")}"`;
}
