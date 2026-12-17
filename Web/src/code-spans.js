// Where a code span ends, in one place for everything that has to skip code in the source of a line (the comments, the
// notes). Markdown has one rule and the editor reads it the same way (`CodeSpans` of MarkdownKit): the span opened by a
// run of backticks ends at the next run of exactly the same length, a longer or a shorter run is not its end.

/** The number of backticks in the run that starts at `at`. */
export function backtickRun(src, at) {
  let n = 0;
  while (src.charCodeAt(at + n) === 0x60) n++;
  return n;
}

/**
 * The end (exclusive) of the code span opened by the run of backticks at `at`, or -1 when no run of the same length closes
 * it before `limit` (the backticks are then text).
 */
export function codeSpanEnd(src, at, limit) {
  const n = backtickRun(src, at);
  let i = at + n;
  while (i < limit) {
    if (src.charCodeAt(i) === 0x60) {
      const m = backtickRun(src, i);
      if (m === n) return i + m <= limit ? i + m : -1;
      i += m;
    } else {
      i++;
    }
  }
  return -1;
}
