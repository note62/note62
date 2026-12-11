// DOM post-processing after morphdom that does not depend on the rest of the app.

/**
 * Marks due dates in the past. A date belongs to the nearest task (list item), not to an ancestor:
 * an open subtask below a finished parent is still overdue.
 */
export function markOverdue(root, today) {
  for (const el of root.querySelectorAll(".chip-date")) {
    const task = el.closest("li.task");
    const closed = task ? task.classList.contains("task-done") || task.classList.contains("task-cancelled") : false;
    el.classList.toggle("overdue", el.dataset.date < today && !closed);
  }
}
