// Outline (headings + nested lists) -> markmap tree. Own transform on top of markdown-it so the chunk does
// not need markmap-lib (which brings a second markdown-it, KaTeX, highlight.js and Prism).
// Text of a node is inline HTML produced by markdown-it with `html: false`: raw HTML in the source stays text.

import MarkdownIt from "markdown-it";

const md = new MarkdownIt({ html: false, linkify: false, breaks: false });

/** Returns { content, children } (content is inline HTML); a map with several top-level nodes gets an empty root. */
export function outlineToTree(src) {
  const tokens = md.parse(src, {});
  const root = { content: "", children: [] };
  // headings: stack of { level, node }; the nearest open heading is the parent of what follows
  const headings = [{ level: 0, node: root }];
  // lists: the parents of the items being read (innermost last)
  const listParents = [];
  let lastItem = null;
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    if (t.type === "heading_open") {
      const level = Number(t.tag.slice(1));
      while (headings.at(-1).level >= level) headings.pop();
      const node = { content: inline(tokens[i + 1]), children: [] };
      headings.at(-1).node.children.push(node);
      headings.push({ level, node });
      listParents.length = 0;
      i += 2;
    } else if (t.type === "bullet_list_open" || t.type === "ordered_list_open") {
      listParents.push(listParents.length === 0 ? headings.at(-1).node : lastItem);
    } else if (t.type === "bullet_list_close" || t.type === "ordered_list_close") {
      listParents.pop();
    } else if (t.type === "list_item_open") {
      lastItem = { content: "", children: [] };
      listParents.at(-1).children.push(lastItem);
    } else if (t.type === "paragraph_open") {
      const content = inline(tokens[i + 1]);
      if (listParents.length === 0) {
        headings.at(-1).node.children.push({ content, children: [] });
      } else if (lastItem && lastItem.content === "") {
        lastItem.content = content; // first paragraph of the item is its label
      } else {
        lastItem.children.push({ content, children: [] });
      }
      i += 2;
    }
  }
  // a single top-level heading is the root of the map
  return root.children.length === 1 ? root.children[0] : root;
}

function inline(token) {
  return token && token.children ? md.renderer.renderInline(token.children, md.options, {}) : "";
}
