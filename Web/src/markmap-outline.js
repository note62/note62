// Outline (headings + nested lists) -> markmap tree. Own transform on top of markdown-it so the chunk does
// not need markmap-lib (which brings a second markdown-it, KaTeX, highlight.js and Prism).
// Text of a node is inline HTML produced by markdown-it with `html: false`: raw HTML in the source stays text.
// Links get the same decoration as in the note (external marker, note path), so a click is handled by the page.

import MarkdownIt from "markdown-it";
import { linksPlugin } from "./plugins/blocks.js";

const md = new MarkdownIt({ html: false, linkify: false, breaks: false }).use(linksPlugin);

/**
 * Returns { content, children } (content is inline HTML); a map with several top-level nodes gets an empty root.
 * `notePath` is the note the map is in (relative links are resolved against it).
 */
export function outlineToTree(src, notePath = "") {
  const env = { notePath };
  const tokens = md.parse(src, env);
  const inline = (token) => (token && token.children ? md.renderer.renderInline(token.children, md.options, env) : "");
  const root = { content: "", children: [] };
  // headings: stack of { level, node }; the nearest open heading is the parent of what follows
  const headings = [{ level: 0, node: root }];
  const lists = []; // the node each open list adds its items to
  const items = []; // the open list items (innermost last)
  const container = () => items.at(-1) ?? headings.at(-1).node;
  // text inside an item: the first one is its label, the rest are children
  const addText = (content) => {
    const owner = container();
    if (items.length > 0 && owner.content === "" && owner.children.length === 0) owner.content = content;
    else owner.children.push({ content, children: [] });
  };
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    if (t.type === "heading_open") {
      const content = inline(tokens[i + 1]);
      if (items.length > 0) {
        addText(content); // a heading inside a list item belongs to the item
      } else {
        const level = Number(t.tag.slice(1));
        while (headings.at(-1).level >= level) headings.pop();
        const node = { content, children: [] };
        headings.at(-1).node.children.push(node);
        headings.push({ level, node });
      }
      i += 2;
    } else if (t.type === "bullet_list_open" || t.type === "ordered_list_open") {
      lists.push(container());
    } else if (t.type === "bullet_list_close" || t.type === "ordered_list_close") {
      lists.pop();
    } else if (t.type === "list_item_open") {
      const item = { content: "", children: [] };
      lists.at(-1).children.push(item);
      items.push(item);
    } else if (t.type === "list_item_close") {
      items.pop();
    } else if (t.type === "paragraph_open") {
      addText(inline(tokens[i + 1]));
      i += 2;
    }
  }
  // a single top-level heading is the root of the map
  return root.children.length === 1 ? root.children[0] : root;
}
