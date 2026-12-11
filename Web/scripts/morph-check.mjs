// Debug helper: does morphdom keep node identity when a paragraph is inserted at the top?
import { JSDOM } from "jsdom";
import morphdom from "morphdom";
import { renderMarkdown } from "../src/render.js";

const dom = new JSDOM("<main id='content'></main>");
const doc = dom.window.document;
globalThis.HTMLElement = dom.window.HTMLElement;
globalThis.document = doc;
const content = doc.getElementById("content");
const long = Array.from({ length: 300 }, (_, i) => `## Nadpis ${i}\n\nOdstavec číslo ${i}\n`).join("\n");

function morph(html) {
  const wrap = doc.createElement("div");
  wrap.id = "content";
  wrap.innerHTML = html;
  morphdom(content, wrap, { childrenOnly: true, onBeforeElUpdated: (a, b) => !a.isEqualNode(b) });
}

morph(renderMarkdown(long));
const p = content.querySelectorAll("p")[150];
p.__kept = true;
const h = content.querySelector("#nadpis-150");
h.__kept = true;
const t0 = performance.now();
morph(renderMarkdown("Nový první odstavec.\n\n" + long + "\n\nNa konci."));
console.log("ms", (performance.now() - t0).toFixed(1));
console.log("p[151] kept:", content.querySelectorAll("p")[151].__kept === true, "p[150] kept:", content.querySelectorAll("p")[150].__kept === true, "h kept:", content.querySelector("#nadpis-150").__kept === true);
