// The direction of every block (docs/04, "Text direction"): a paragraph, a heading or a cell goes with the words of its
// text, a container (a quote, a list, an item, a table, a callout) with the words of all the text inside it. A block
// gets `dir` only where it differs from the block around it, so a note written left to right renders as it always
// did. Code, formulas and diagrams have no words here and the style keeps them left to right (preview.css).

import { addTally, tally, tallyDirection } from "../direction.js";
import { displayText } from "./wikilinks.js";

// the parts of a table follow the table, only its cells may differ
const STRUCTURE = new Set(["thead_open", "tbody_open", "tr_open"]);
// the footnotes are drawn by renderers that write no attributes: their blocks are not around anything, the blocks
// inside them say their own direction
const TRANSPARENT = new Set(["footnote_block_open", "footnote_open"]);

/** The text of an inline token as words: the text it shows (a wikilink its alias or target, a tag its name), with no code, formula or markup. */
function words(inline) {
  let text = "";
  for (const child of inline.children || []) {
    if (child.type === "text") text += child.content;
    else if (child.type === "note62_wikilink") text += displayText(child.meta);
    else if (child.type === "note62_tag") text += " " + child.content + " ";
    else if (child.type === "softbreak" || child.type === "hardbreak" || child.type === "code_inline" || child.type === "math_inline") text += " ";
  }
  return text;
}

export default function directionPlugin(md) {
  md.core.ruler.push("note62_direction", (state) => {
    const tokens = state.tokens;
    // pass 1: the tally of every block, from the inline text inside it
    const tallies = new Map();
    // a list item goes with its own first paragraph (its marker stands by that text), not with the lists inside it:
    // the paragraph of a tight item is not drawn and could not say that it differs
    const leads = new Map();
    const open = [];
    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i];
      if (token.type === "inline") {
        // a callout title that the note does not write is a word of the app, not of the note
        if (open.length && !token.note62NoPosition) addTally(open[open.length - 1].tally, tally(words(token)));
      } else if (token.nesting === 1) {
        open.push({ index: i, tally: { rtl: 0, ltr: 0, first: null } });
      } else if (token.nesting === -1) {
        const done = open.pop();
        if (!done) continue;
        tallies.set(done.index, done.tally);
        const parent = open[open.length - 1];
        if (!parent) continue;
        addTally(parent.tally, done.tally);
        if (token.type === "paragraph_close" && tokens[parent.index].type === "list_item_open" && !leads.has(parent.index)) {
          leads.set(parent.index, done.tally);
        }
      }
    }
    if (![...tallies.values()].some((t) => t.rtl > 0)) return;
    // pass 2: `dir` where a block differs from the one around it (the page is left to right)
    const around = ["ltr"];
    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i];
      if (token.nesting === 1) {
        const inherited = around[around.length - 1];
        if (TRANSPARENT.has(token.type)) {
          around.push(inherited);
          continue;
        }
        const lead = leads.has(i) ? tallyDirection(leads.get(i)) : null;
        const whole = tallyDirection(tallies.get(i) || { rtl: 0, ltr: 0 });
        const own = (!STRUCTURE.has(token.type) && (lead || whole)) || inherited;
        if (own !== inherited) token.attrSet("dir", own);
        around.push(own);
      } else if (token.nesting === -1 && around.length > 1) {
        around.pop();
      }
    }
  });
}
