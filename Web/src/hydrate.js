// DOM post-processing after morphdom that does not depend on the rest of the app.

import { own } from "./util.js";

/**
 * An `Intl.DateTimeFormat` for the locale the app hands over (`labels.locale`, a BCP 47 tag with the region);
 * a locale the page does not know falls back to the one of the page. `labels.hourCycle` (`h11`, `h12`, `h23`,
 * `h24`) is the 12 or 24 hours the person has chosen; without it the locale decides.
 */
function dateFormat(labels, options) {
  const withCycle = labels && own(labels, "hourCycle") && "hour" in options ? { ...options, hourCycle: labels.hourCycle } : options;
  try {
    return new Intl.DateTimeFormat((labels && labels.locale) || undefined, withCycle);
  } catch {
    return new Intl.DateTimeFormat(undefined, withCycle);
  }
}

/**
 * A whole number or a count as the locale writes it (`1,000` for en-US, `1 000` with a no-break space for cs-CZ), in the
 * locale the app hands over (`labels.locale`). Not a number: the text itself.
 */
export function formatNumber(value, labels) {
  const number = Number(value);
  if (value === null || value === undefined || value === "" || !Number.isFinite(number)) return String(value ?? "");
  try {
    return new Intl.NumberFormat((labels && labels.locale) || undefined).format(number);
  } catch {
    return new Intl.NumberFormat(undefined).format(number);
  }
}

/** A time of the day `H:MM` or `HH:MM` as the locale writes it (`3:05 PM`, `15:05`); the text itself when it is not one. */
export function formatTime(time, labels) {
  const m = /^(\d{1,2}):(\d{2})$/.exec(String(time || ""));
  if (!m || Number(m[1]) > 23 || Number(m[2]) > 59) return String(time ?? "");
  const instant = new Date(Date.UTC(1970, 0, 1, Number(m[1]), Number(m[2])));
  return dateFormat(labels, { hour: "numeric", minute: "2-digit", timeZone: "UTC" }).format(instant);
}

/** A calendar day `YYYY-MM-DD` as the locale writes a short date with the year (`Dec 10, 2026`, `10. 12. 2026`). */
export function formatDay(date, labels) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(date || ""));
  if (!m) return String(date ?? "");
  const instant = new Date(Date.UTC(Number(m[1]), Number(m[2]) - 1, Number(m[3]), 12));
  return dateFormat(labels, { day: "numeric", month: "numeric", year: "numeric", timeZone: "UTC" }).format(instant);
}

const UNITS = new Set(["day", "week", "month", "year"]);
const WEEKDAYS = new Set(["mon", "tue", "wed", "thu", "fri", "sat", "sun"]);

/**
 * A repeat token (`every 2 weeks`, `every mon,thu`) in words, in the language of the app: the same texts as the
 * editor (`labels["repeat.week"]`, `labels["repeat.week.few"]` with `%d`, `labels["repeat.weekdays"]` with `%@`).
 * Null when the labels do not have them: the chip then keeps the token as it is written.
 */
export function repeatText(token, labels) {
  const text = String(token).trim().toLowerCase();
  const interval = /^every (?:(\d+) )?(day|week|month|year)s?$/.exec(text);
  if (interval && UNITS.has(interval[2])) {
    const count = interval[1] === undefined ? 1 : Number(interval[1]);
    const unit = interval[2];
    if (count === 1) return own(labels, `repeat.${unit}`) ?? null;
    let category = "other";
    try {
      // The templates are in the language of the app (`repeatLocale`), which can differ from the locale of dates.
      const language = (labels && (own(labels, "repeatLocale") ? labels.repeatLocale : labels.locale)) || undefined;
      category = new Intl.PluralRules(language).select(count);
    } catch {
      // a locale the page does not know: the general form
    }
    const template = own(labels, `repeat.${unit}.${category}`) ?? own(labels, `repeat.${unit}.other`);
    return template === undefined ? null : template.replace("%d", String(count));
  }
  const weekdays = /^every ([a-z]{3}(?:,[a-z]{3})*)$/.exec(text);
  if (weekdays) {
    const names = weekdays[1].split(",").map((day) => (WEEKDAYS.has(day) ? own(labels, `repeat.weekday.${day}`) : undefined));
    const format = own(labels, "repeat.weekdays");
    if (format === undefined || names.some((name) => name === undefined)) return null;
    return format.replace("%@", names.join(", "));
  }
  return null;
}

/**
 * Marks due dates in the past. A date belongs to the nearest task (list item), not to an ancestor:
 * an open subtask below a finished parent is still overdue. A date alone is overdue from the next day on; one with a
 * time (`data-time`, HH:MM) from that minute on, when `time` (the minute now, HH:MM) is known.
 */
export function markOverdue(root, today, time = "", labels = null) {
  if (labels) localizeChips(root, labels);
  for (const el of root.querySelectorAll(".chip-date")) {
    // A chip without a date of its own (it is only text) is left as it is.
    if (!el.dataset.date) continue;
    if (labels) el.textContent = dueText(el.dataset.date, el.dataset.time, today, labels);
    // The task is a list item of a note or a card of a board (`div.view-card`).
    const task = el.closest("li.task, .view-card");
    const closed = task ? ["task-done", "task-cancelled", "task-postponed"].some((c) => task.classList.contains(c)) : false;
    const date = el.dataset.date;
    const late = date < today || (date === today && !!time && !!el.dataset.time && el.dataset.time <= time);
    el.classList.toggle("overdue", late && !closed);
  }
}

/** The completion date and the repeat of a task in words and in the locale; the page keeps the written token in `data-*`. */
function localizeChips(root, labels) {
  for (const el of root.querySelectorAll(".chip-done[data-date]")) el.textContent = formatDay(el.dataset.date, labels);
  for (const el of root.querySelectorAll(".chip-repeat[data-repeat]")) {
    const words = repeatText(el.dataset.repeat, labels);
    if (words !== null) el.textContent = words;
  }
}

/** The same for the given top-level nodes only (an incremental update touches a few blocks). */
export function markOverdueIn(nodes, today, time = "", labels = null) {
  for (const node of nodes) if (node.nodeType === 1) markOverdue(node, today, time, labels);
}

/**
 * The due date as the list of tasks of the app writes it: "Today", "Tomorrow", else the day and the abbreviated
 * month (with the year when it is not this year), then the time. The page keeps the ISO date in `data-date`.
 */
export function dueText(date, time, today, labels) {
  const parse = (iso) => {
    const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(iso || "");
    return m ? new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]), 12) : null;
  };
  const day = parse(date);
  const now = parse(today);
  if (!day || !now) return time ? `${date} ${formatTime(time, labels)}` : String(date);
  const tomorrow = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, 12);
  let text;
  if (day.getTime() === now.getTime()) text = labels.today || "Today";
  else if (day.getTime() === tomorrow.getTime()) text = labels.tomorrow || "Tomorrow";
  else {
    const options =
      day.getFullYear() === now.getFullYear() ? { day: "numeric", month: "short" } : { day: "numeric", month: "short", year: "numeric" };
    text = dateFormat(labels, options).format(day);
  }
  return time ? `${text} ${formatTime(time, labels)}` : text;
}
