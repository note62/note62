// What is under the pointer when the reader opens the context menu (docs/04, "Kontextové menu"). The page only
// describes the spot; the host builds the native menu from it. Nothing is trusted from the DOM that a note's raw
// HTML could forge: the task of a ```tasks block is looked up in what Swift supplied (as for a click on its circle).

const TASK_STATES = new Set(["open", "progress", "done", "cancelled", "postponed"]);

/** data-line is user-controllable through raw HTML: only a non-negative integer is a source line. */
export function sourceLine(el) {
  const n = Number(el.dataset.line);
  return Number.isInteger(n) && n >= 0 ? n : null;
}

/**
 * The task of a ```tasks block that the list item stands for, as Swift supplied it ({path, line, source}), or null.
 * The page never sends a path it read from the DOM.
 */
export function viewTaskRef(viewItem, taskViews) {
  if (!viewItem || !viewItem.closest(".tasks-view") || typeof viewItem.dataset.taskBlock !== "string") return null;
  const view = taskViews && Object.hasOwn(taskViews, viewItem.dataset.taskBlock) ? taskViews[viewItem.dataset.taskBlock] : null;
  const items = view && (Array.isArray(view) ? view : view.items);
  const index = Number(viewItem.dataset.taskIndex);
  const item = Array.isArray(items) && Number.isInteger(index) ? items[index] : null;
  if (item && typeof item.path === "string" && Number.isInteger(item.line) && item.line >= 0) {
    return { path: item.path, line: item.line, source: String(item.source || "") };
  }
  return null;
}

/** The name a note is linked by when the link has none of its own: its path without `.md` (`[[Other]]`). */
function targetOfPath(path) {
  return path.replace(/\.md$/i, "");
}

/**
 * The link `link` stands for, as the click would act on it, or null when it opens nothing (in-page anchors such as
 * footnotes, the table of contents and `[[#Heading]]`, unresolved or empty links, plain raw-HTML anchors). The path of
 * a link of a view block comes from what Swift supplied, never from the DOM.
 */
function describeLink(link, env) {
  const href = link.getAttribute("href") || "";
  if (link.dataset.external) return { url: href };
  if (href.startsWith("#")) return null;
  const viewBlock = link.classList.contains("view-note") ? link.closest(".view-block") : null;
  if (viewBlock) {
    const views = env && env.viewBlocks;
    const key = viewBlock.dataset.viewBlock;
    const data = typeof key === "string" && views && Object.hasOwn(views, key) ? views[key] : null;
    const path = data && Array.isArray(data.notes) ? data.notes[Number(link.dataset.viewNote)] : null;
    return typeof path === "string" && path !== "" ? { target: targetOfPath(path), path, fragment: "" } : null;
  }
  if (!(link.classList.contains("wikilink") || link.classList.contains("md-link") || link.classList.contains("embed-file"))) return null;
  const path = link.dataset.path || null;
  // `[text](Other.md)` and embedded files carry only the resolved path; the name to copy comes from it
  const name = link.dataset.target || (path ? targetOfPath(path) : "");
  if (name === "") return null;
  const out = { target: name, path, fragment: link.dataset.fragment || "" };
  const taskLine = link.classList.contains("task-note") ? Number(link.dataset.taskLine) : NaN;
  if (Number.isInteger(taskLine) && taskLine >= 0) out.atLine = taskLine;
  return out;
}

/**
 * The description of the spot `target` for the host: `{task?, link?, image?, selection, line?}`.
 * `env` is what Swift supplied (`taskViews`); `selectionText` is the selected text of the page.
 */
export function describeContext(target, env, selectionText) {
  const out = { selection: typeof selectionText === "string" && selectionText !== "" };
  const block = target.closest("[data-line]");
  const line = block ? sourceLine(block) : null;
  if (line !== null) out.line = line;

  const item = target.closest("li");
  if (item && item.classList.contains("task") && !item.closest(".transclusion")) {
    const state = item.dataset.task;
    if (TASK_STATES.has(state)) {
      const circle = item.querySelector(":scope > button.task-circle, :scope > p > button.task-circle");
      if (item.closest(".tasks-view")) {
        const ref = circle ? viewTaskRef(item, env && env.taskViews) : null;
        if (ref) out.task = { state, ...ref };
      } else {
        const itemLine = sourceLine(item);
        if (circle && itemLine !== null) out.task = { state, line: itemLine };
      }
    }
  }

  const link = target.closest("a");
  if (link) {
    const described = describeLink(link, env);
    if (described) out.link = described;
  }

  const image = target.closest("img");
  if (image) {
    const src = image.currentSrc || image.getAttribute("src") || "";
    if (src) out.image = src;
  }
  return out;
}
