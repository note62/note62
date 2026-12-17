// Sorting and the summary row of a table (docs/22 "Řazení", "Souhrnný řádek"): the `sort n:asc|desc` and
// `sum|avg|count|min|max` items of the directive lines. Pure functions over the cells already read by `tabletypes.js`:
// a cell is `{ kind: "ok" | "empty" | "bad", value?, time?, checked?, text? }`. Numbers are decimal texts and are
// calculated as scaled BigInts, so `0.1 + 0.2` is `0.3`.

import { items } from "./tablewidths.js";

const NUMERIC = new Set(["number", "money", "percent"]);

/** The first valid `sort n[:asc|:desc]` of a directive line as `{ priority, desc }`, or null. */
export function lineSort(line) {
  for (const item of items(line)) {
    const m = /^sort\s+(\d{1,4})(?:\s*:\s*(asc|desc))?$/i.exec(item);
    if (m) return { priority: Number(m[1]), desc: (m[2] || "").toLowerCase() === "desc" };
  }
  return null;
}

/** The first summary function (`sum`, `avg`, `count`, `min`, `max`) of a directive line, or null. */
export function lineSummary(line) {
  for (const item of items(line)) {
    const m = /^(sum|avg|count|min|max)$/i.exec(item);
    if (m) return m[1].toLowerCase();
  }
  return null;
}

/** Whether the function means something for the column type (`spec` is null for a text column). */
export function summaryUsable(fn, spec) {
  if (fn === "count") return true;
  if (!spec) return false;
  if (fn === "sum" || fn === "avg") return NUMERIC.has(spec.type);
  return NUMERIC.has(spec.type) || spec.type === "date";
}

const decimalsOf = (s) => (s.indexOf(".") < 0 ? 0 : s.length - s.indexOf(".") - 1);

function toScaled(text, scale) {
  const neg = text.startsWith("-");
  const [whole, fraction = ""] = (neg ? text.slice(1) : text).split(".");
  const n = BigInt(whole + fraction.padEnd(scale, "0"));
  return neg ? -n : n;
}

function fromScaled(n, scale) {
  const neg = n < 0n;
  const digits = (neg ? -n : n).toString().padStart(scale + 1, "0");
  const text = scale ? `${digits.slice(0, -scale)}.${digits.slice(-scale)}` : digits;
  return (neg && /[1-9]/.test(text) ? "-" : "") + text;
}

/** The most decimals of the values (a loop: a long column must not become a list of arguments). */
function maxDecimals(cells) {
  let most = 0;
  for (const c of cells) most = Math.max(most, decimalsOf(c.value));
  return most;
}

const readyCells = (cells) => cells.filter((c) => c && c.kind === "ok");

/** Sort keys of a column: BigInt for numbers, a string for dates and text, 0 or 1 for `bool`; null for an empty or unreadable cell. */
function columnKeys(cells, spec) {
  if (spec && spec.type === "bool") return cells.map((c) => (c && c.kind === "ok" ? (c.checked ? 1 : 0) : null));
  if (spec && NUMERIC.has(spec.type)) {
    const scale = maxDecimals(readyCells(cells));
    return cells.map((c) => (c && c.kind === "ok" ? toScaled(c.value, scale) : null));
  }
  if (spec && spec.type === "date") return cells.map((c) => (c && c.kind === "ok" ? `${c.value}T${c.time || "00:00"}` : null));
  return cells.map((c) => (c && c.kind === "ok" ? c.text : null));
}

/**
 * The new order of `rows` (each `{ cells }`) as the indices of the old one. `sorts` are `{ col, desc, spec }` in order of
 * priority. Empty and unreadable values go last whatever the direction; the sort is stable.
 */
export function sortOrder(rows, sorts, locale) {
  const collator = new Intl.Collator(locale || undefined, { sensitivity: "accent", numeric: false });
  const columns = sorts.map((s) => ({ ...s, keys: columnKeys(rows.map((r) => r.cells[s.col]), s.spec) }));
  const order = rows.map((_, i) => i);
  order.sort((a, b) => {
    for (const { desc, keys, spec } of columns) {
      const x = keys[a];
      const y = keys[b];
      if (x === null || y === null) {
        if (x === y) continue;
        return x === null ? 1 : -1;
      }
      let c;
      if (typeof x === "string" && !(spec && spec.type === "date")) c = collator.compare(x, y);
      else c = x < y ? -1 : x > y ? 1 : 0;
      if (c !== 0) return desc ? -c : c;
    }
    return a - b;
  });
  return order;
}

/**
 * The summary of one column over all its `cells`: `{ type, value, time?, digits? }` in the machine form of a typed cell,
 * or null when there is nothing to show (no readable value for `avg`, `min`, `max`).
 */
export function summarize(fn, spec, cells) {
  const present = cells.filter((c) => c && (fn === "count" ? c.kind !== "empty" : c.kind === "ok"));
  if (fn === "count") return { type: "number", value: String(present.length), digits: "0" };
  if (spec.type === "date") {
    const keyed = present.map((c) => ({ c, key: `${c.value}T${c.time || "00:00"}` }));
    if (!keyed.length) return null;
    const best = keyed.reduce((a, b) => (fn === "min" ? (b.key < a.key ? b : a) : b.key > a.key ? b : a));
    return { type: "date", value: best.c.value, time: best.c.time };
  }
  if (!present.length && fn !== "sum") return null;
  const scale = maxDecimals(present);
  const scaled = present.map((c) => toScaled(c.value, scale));
  if (fn === "min" || fn === "max") {
    const at = scaled.reduce((best, n, i) => (fn === "min" ? (n < scaled[best] ? i : best) : n > scaled[best] ? i : best), 0);
    return { type: spec.type, value: present[at].value };
  }
  const total = scaled.reduce((a, b) => a + b, 0n);
  if (fn === "sum") return { type: spec.type, value: fromScaled(total, scale) };
  // the average has at least two decimals; the last one is rounded half away from zero
  // rounded once, at the precision the column shows; a money column without digits is rounded by its currency later
  const places = typeof spec.digits === "number" ? spec.digits : spec.type === "money" ? Math.max(scale, 12) : Math.max(scale, 2);
  // total / count at `places` decimals: fewer places than the values have go into the denominator, so it is rounded once
  const shift = places - scale;
  const numerator = shift >= 0 ? total * 10n ** BigInt(shift) : total;
  const denominator = BigInt(scaled.length) * (shift >= 0 ? 1n : 10n ** BigInt(-shift));
  const magnitude = (numerator < 0n ? -numerator : numerator) * 2n + denominator;
  const rounded = magnitude / (denominator * 2n);
  const avg = numerator < 0n ? -rounded : rounded;
  return { type: spec.type, value: fromScaled(avg, places) };
}
