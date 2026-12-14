// Canonical serialisation of a DOM subtree for comparing two renderings of the same note.
// Attributes are sorted (morphdom updates an element in place, which can move an attribute to the end,
// a freshly parsed element has them in source order). What the page adds after rendering is left out: the
// contents of diagrams (SVG is produced asynchronously), PDF frames, and the `overdue` mark of due dates, and the zoom decoration of shrunk diagrams.

// set by diagram-zoom.js on a shrunk diagram
const ZOOM_ATTRS = ["tabindex", "role", "aria-label"];

export function canonical(node) {
  if (node.nodeType === 3) return node.nodeValue.replace(/&/g, "&amp;").replace(/</g, "&lt;");
  if (node.nodeType !== 1) return "";
  const diagram = node.classList.contains("diagram");
  const pdf = node.classList.contains("embed-pdf");
  const attrs = Array.from(node.attributes)
    .filter((a) => !((diagram && ["data-done", "data-theme", ...ZOOM_ATTRS].includes(a.name)) || (pdf && a.name === "data-ready")))
    .map((a) => {
      let value = a.value;
      if (a.name === "class") value = value.split(/\s+/).filter((c) => c !== "overdue" && !(diagram && (c === "has-error" || c === "zoomable"))).join(" ");
      return `${a.name}="${value.replace(/"/g, "&quot;")}"`;
    })
    .sort()
    .join(" ");
  const inner = diagram || pdf ? "" : Array.from(node.childNodes).map(canonical).join("");
  return `<${node.localName}${attrs ? " " + attrs : ""}>${inner}</${node.localName}>`;
}

export function canonicalChildren(root) {
  return Array.from(root.childNodes).map(canonical).join("");
}
