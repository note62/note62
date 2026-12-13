// Lazy chunk: Graphviz (DOT) via @viz-js/viz. The engine is a single instance, created on first use.
// The package ships Graphviz compiled to WebAssembly (inlined in the module, no separate file to fetch).
import { instance } from "@viz-js/viz";

let vizPromise = null;

/**
 * Renders DOT source to an SVG string. `colors` ({ text }) replaces Graphviz' default black so the
 * diagram follows the light / dark theme; anything the source sets explicitly wins (these are defaults).
 * Throws an Error with Graphviz' own messages when the source is invalid.
 */
export async function renderDot(src, { text = "#000000" } = {}) {
  vizPromise ||= instance();
  const viz = await vizPromise;
  const result = viz.render(src, {
    format: "svg",
    graphAttributes: { bgcolor: "transparent", fontcolor: text, fontname: "Helvetica" },
    nodeAttributes: { color: text, fontcolor: text, fontname: "Helvetica" },
    edgeAttributes: { color: text, fontcolor: text, fontname: "Helvetica" },
  });
  if (result.status !== "success") {
    const messages = result.errors.map((e) => e.message).filter(Boolean);
    throw new Error(messages.join("\n") || "Graphviz failed");
  }
  return result.output;
}

/** Version of the bundled Graphviz (for diagnostics and the test of the WebAssembly path). */
export async function graphvizVersion() {
  vizPromise ||= instance();
  return (await vizPromise).graphvizVersion;
}
