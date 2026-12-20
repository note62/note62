// The direction a paragraph is written in (docs/02, "Text direction"): the same rule as `TextDirection` of MarkdownKit,
// which the editor uses; both are tested against test/fixtures/text-direction.json. Nothing in the note says it.
//
// A word goes with the direction most of its letters have, a paragraph with the direction most of its words have; a
// tie goes to the direction of the first letter. Digits, marks and punctuation have none.

const LETTER = /\p{L}/u;
const SPACE = /\p{White_Space}/u;

function isRightToLeftBlock(cp) {
  return (
    (cp >= 0x0590 && cp <= 0x08ff) ||
    (cp >= 0xfb1d && cp <= 0xfdff) ||
    (cp >= 0xfe70 && cp <= 0xfeff) ||
    (cp >= 0x10800 && cp <= 0x10fff) ||
    (cp >= 0x1e800 && cp <= 0x1efff)
  );
}

/** "rtl", "ltr", or null for a character that is not a letter. */
function strong(ch, cp) {
  if (cp < 0x80) return (cp >= 65 && cp <= 90) || (cp >= 97 && cp <= 122) ? "ltr" : null;
  if (!LETTER.test(ch)) return null;
  return isRightToLeftBlock(cp) ? "rtl" : "ltr";
}

/** The words of each direction in a text: `{ rtl, ltr, first }`; tallies of several paragraphs add up (`addTally`). */
export function tally(text) {
  const out = { rtl: 0, ltr: 0, first: null };
  let right = 0;
  let left = 0;
  let wordFirst = null;
  const endWord = () => {
    if (right > left || (right === left && wordFirst === "rtl" && right > 0)) out.rtl++;
    else if (left > 0) out.ltr++;
    right = 0;
    left = 0;
    wordFirst = null;
  };
  for (const ch of text) {
    const cp = ch.codePointAt(0);
    if (cp < 0x80 ? cp === 32 || (cp >= 9 && cp <= 13) : SPACE.test(ch)) {
      endWord();
      continue;
    }
    const d = strong(ch, cp);
    if (!d) continue;
    if (d === "rtl") right++;
    else left++;
    wordFirst ||= d;
    out.first ||= d;
  }
  endWord();
  return out;
}

export function addTally(into, other) {
  into.rtl += other.rtl;
  into.ltr += other.ltr;
  into.first ||= other.first;
  return into;
}

/** "rtl", "ltr", or null when the tally has no word of a direction. */
export function tallyDirection(t) {
  if (t.rtl > t.ltr) return "rtl";
  if (t.ltr > t.rtl) return "ltr";
  return t.rtl > 0 ? t.first : null;
}

export const textDirection = (text) => tallyDirection(tally(text));
