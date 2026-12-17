// Scroll synchronisation by source line (docs/04). Every block element carries data-line (first
// source line, 0-based) and data-line-end (exclusive). The index is rebuilt lazily after each update.

export class LineIndex {
  constructor(root) {
    this.root = root;
    this.items = null;
    this.sorted = null;
  }

  invalidate() {
    this.items = null;
    this.sorted = null;
  }

  build() {
    if (this.items) return this.items;
    const items = [];
    for (const el of this.root.querySelectorAll("[data-line]")) {
      const start = Number(el.dataset.line);
      const end = Number(el.dataset.lineEnd);
      // blocks inside a folded <details> have no box: they map to the nearest rendered ancestor
      if (el.getClientRects().length === 0) continue;
      if (Number.isFinite(start)) items.push({ el, start, end: Number.isFinite(end) ? end : start + 1 });
    }
    this.items = items;
    // a sorted table shows its rows in another order than the source: the lookup by line needs them by start line
    // (a stable sort keeps a parent before its children); the viewport lookups keep the order of the page
    this.sorted = items.some((it, i) => i > 0 && it.start < items[i - 1].start)
      ? items
          .map((it, i) => ({ it, i }))
          .sort((a, b) => a.it.start - b.it.start || a.i - b.i)
          .map((x) => x.it)
      : items;
    return items;
  }

  /** Innermost block containing `line`, or the closest block before it. */
  find(line) {
    this.build();
    const items = this.sorted;
    if (!items.length) return null;
    // last item (by start line) whose start <= line
    let lo = 0;
    let hi = items.length - 1;
    let found = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (items[mid].start <= line) {
        found = mid;
        lo = mid + 1;
      } else hi = mid - 1;
    }
    if (found < 0) return items[0];
    // walk back to the innermost element that still contains the line (parents precede children)
    for (let i = found; i >= 0 && i > found - 64; i--) {
      if (items[i].start <= line && line < items[i].end) return items[i];
    }
    return items[found];
  }

  /** Scrolls so the given (fractional) source line is at the top of the viewport. */
  scrollToLine(line) {
    const item = this.find(Math.floor(line));
    if (!item) return null;
    // before the first block (the frontmatter, which the preview does not show, or blank lines): the top
    if (line < item.start) {
      window.scrollTo(0, 0);
      return 0;
    }
    const rect = item.el.getBoundingClientRect();
    const span = Math.max(item.end - item.start, 1);
    const frac = Math.min(Math.max((line - item.start) / span, 0), 1);
    // blocks with children (lists, quotes) interpolate over the whole height, which is close enough
    const y = rect.top + window.scrollY + frac * rect.height;
    window.scrollTo(0, Math.max(0, y));
    return y;
  }

  /** Source line (fractional) at the top of the viewport; inverse of scrollToLine. */
  lineAtTop() {
    const items = this.build();
    if (!items.length) return 0;
    // at the very top the editor shows its first line (the frontmatter, when the note has one), whatever the
    // first block is: this is the other half of `scrollToLine` mapping those lines to the top
    if (window.scrollY <= 0.5) return 0;
    // first element whose bottom is below the top edge, innermost wins
    let lo = 0;
    let hi = items.length - 1;
    let found = items.length - 1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (items[mid].el.getBoundingClientRect().bottom > 1) {
        found = mid;
        hi = mid - 1;
      } else lo = mid + 1;
    }
    const item = items[found];
    const rect = item.el.getBoundingClientRect();
    const frac = rect.height > 0 ? Math.min(Math.max(-rect.top / rect.height, 0), 1) : 0;
    return item.start + frac * Math.max(item.end - item.start, 1);
  }

  firstVisibleElement() {
    const items = this.build();
    if (!items.length) return null;
    let lo = 0;
    let hi = items.length - 1;
    let found = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (items[mid].el.getBoundingClientRect().bottom > 1) {
        found = mid;
        hi = mid - 1;
      } else lo = mid + 1;
    }
    return found < 0 ? null : items[found].el;
  }
}
