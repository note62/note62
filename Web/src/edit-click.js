// ⌥-click: into the editor, at the spot that was clicked (docs/04, "Výběr a vstup do editace").

import { sourceLine } from "./context-menu.js";
import { isEditClick, lineElement, sourcePoint, sourcePosition } from "./selection.js";

/** The caret position under a point of the page (WebKit: `caretRangeFromPoint`), or null. */
function caretAt(doc, x, y) {
  if (doc.caretRangeFromPoint) {
    const range = doc.caretRangeFromPoint(x, y);
    return range ? { node: range.startContainer, offset: range.startOffset } : null;
  }
  const position = doc.caretPositionFromPoint ? doc.caretPositionFromPoint(x, y) : null;
  return position ? { node: position.offsetNode, offset: position.offset } : null;
}

/**
 * The gesture belongs to the whole page, so it is taken in the capture phase, before anything below the document sees
 * the click (the zoom of a diagram, a link, a task circle): they are only looked at, not used. The spot is the line
 * and the word under the pointer; without a caret the block. `post` gets `{type: "editAt", line, word, occurrence,
 * offset}`, and `sourceLine`, `sourceColumn` where the parser knows the very position in the source (`sourcePosition`, in
 * `twin()`: the note rendered with the positions).
 */
export function installEditClick(doc, { post, twin = () => null }) {
  const handler = (event) => {
    const target = event.target instanceof Element ? event.target : null;
    if (!target || !isEditClick(event)) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    // the caret counts only inside what was clicked (the point may be over the padding of another block)
    const caret = caretAt(doc, event.clientX, event.clientY);
    let point = caret && target.contains(caret.node) ? sourcePoint(caret.node, caret.offset) : null;
    if (!point) {
      const block = lineElement(target);
      const line = block ? sourceLine(block) : null;
      point = line === null ? null : { line, word: null, occurrence: 0, offset: 0 };
    }
    // the positions are not on the page (they would cost the parser time at every render): the note is rendered again for the click
    const inside = caret && target.contains(caret.node);
    const position = inside ? sourcePosition(caret.node, caret.offset, twin()) : null;
    if (point) post({ type: "editAt", ...point, ...(position ? { sourceLine: position.line, sourceColumn: position.column } : {}) });
  };
  doc.addEventListener("click", handler, true);
  return () => doc.removeEventListener("click", handler, true);
}
