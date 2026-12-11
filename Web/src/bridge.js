// Validation of what Swift hands to the page (update payloads, theme variables). The data comes from the
// host app, not from the note, but a malformed value must never break the page or reach the DOM unchecked.

/**
 * The text of the note as a change against the text the page holds. The change names the revision and the
 * length it is based on; if either differs from what the page has, Swift must send the whole text.
 */
export function applyPatch(text, patch, shownRev) {
  const ok =
    patch !== null &&
    typeof patch === "object" &&
    Number.isInteger(patch.from) &&
    Number.isInteger(patch.to) &&
    typeof patch.insert === "string" &&
    Number.isInteger(patch.baseLength) &&
    Number.isInteger(patch.baseRev) &&
    patch.baseLength === text.length &&
    patch.baseRev === shownRev &&
    patch.from >= 0 &&
    patch.from <= patch.to &&
    patch.to <= text.length;
  if (!ok) throw new Error("resync");
  return text.slice(0, patch.from) + patch.insert + text.slice(patch.to);
}

const THEME_NAME = /^--n62-[a-z0-9]+(?:-[a-z0-9]+){0,8}$/;
// letters, digits, spaces and the punctuation of colours, lengths, font lists and calc(); no `;` `{` `}` `:` `<` `>` `\` `@` `!`
const THEME_VALUE = /^[\p{L}\p{N} #%.,()/'"+*_-]{1,200}$/u;
const THEME_FORBIDDEN = /url\s*\(|image-set|expression|javascript|attr\s*\(|env\s*\(|src\s*\(/i;

/** A theme variable is `--n62-<name>` with a plain value (colour, length, font list). */
export function validTheme(name, value) {
  return typeof name === "string" && THEME_NAME.test(name) && typeof value === "string" && THEME_VALUE.test(value) && !THEME_FORBIDDEN.test(value);
}
