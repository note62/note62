// A click on a tag of the text shows the notes with it (docs/04). The page only says which tag; the host searches.

/** The name of the tag at `target` (without `#`), or null: not a tag, or one inside a link, which the link takes. */
export function tagAt(target) {
  const tag = target.closest("span.tag");
  if (!tag || tag.closest("a")) return null;
  const name = tag.textContent.replace(/^#/, "");
  return name || null;
}
