// DOM post-processing after morphdom that does not depend on the rest of the app.

/**
 * Marks due dates in the past. A date belongs to the nearest task (list item), not to an ancestor:
 * an open subtask below a finished parent is still overdue. A date alone is overdue from the next day on; one with a
 * time (`data-time`, HH:MM) from that minute on, when `time` (the minute now, HH:MM) is known.
 */
export function markOverdue(root, today, time = "") {
  for (const el of root.querySelectorAll(".chip-date")) {
    const task = el.closest("li.task");
    const closed = task ? task.classList.contains("task-done") || task.classList.contains("task-cancelled") : false;
    const date = el.dataset.date;
    const late = date < today || (date === today && !!time && !!el.dataset.time && el.dataset.time <= time);
    el.classList.toggle("overdue", late && !closed);
  }
}

/** The same for the given top-level nodes only (an incremental update touches a few blocks). */
export function markOverdueIn(nodes, today, time = "") {
  for (const node of nodes) if (node.nodeType === 1) markOverdue(node, today, time);
}
