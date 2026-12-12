// DOM post-processing after morphdom that does not depend on the rest of the app.

/**
 * Marks due dates in the past. A date belongs to the nearest task (list item), not to an ancestor:
 * an open subtask below a finished parent is still overdue. A date alone is overdue from the next day on; one with a
 * time (`data-time`, HH:MM) from that minute on, when `time` (the minute now, HH:MM) is known.
 */
export function markOverdue(root, today, time = "", labels = null) {
  for (const el of root.querySelectorAll(".chip-date")) {
    // A chip without a date of its own (it is only text) is left as it is.
    if (!el.dataset.date) continue;
    if (labels) el.textContent = dueText(el.dataset.date, el.dataset.time, today, labels);
    // The task is a list item of a note or a card of a board (`div.view-card`).
    const task = el.closest("li.task, .view-card");
    const closed = task ? task.classList.contains("task-done") || task.classList.contains("task-cancelled") : false;
    const date = el.dataset.date;
    const late = date < today || (date === today && !!time && !!el.dataset.time && el.dataset.time <= time);
    el.classList.toggle("overdue", late && !closed);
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
  if (!day || !now) return time ? `${date} ${time}` : String(date);
  const tomorrow = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, 12);
  let text;
  if (day.getTime() === now.getTime()) text = labels.today || "Today";
  else if (day.getTime() === tomorrow.getTime()) text = labels.tomorrow || "Tomorrow";
  else {
    const options =
      day.getFullYear() === now.getFullYear() ? { day: "numeric", month: "short" } : { day: "numeric", month: "short", year: "numeric" };
    try {
      text = new Intl.DateTimeFormat(labels.locale || undefined, options).format(day);
    } catch {
      text = new Intl.DateTimeFormat(undefined, options).format(day); // a locale the page does not know
    }
  }
  return time ? `${text} ${time}` : text;
}
