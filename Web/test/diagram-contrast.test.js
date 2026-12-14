// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { contrast, fixSvgTextContrast, parseColor, readableOn } from "../src/diagram-contrast.js";

// Trimmed from real PlantUML output: `participant "Web App" #navy`, `participant DB`, a message and a note.
function diagram(theme, { text, defaultFill, noteFill, line }) {
  return (
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 215 238"><defs/><g>` +
    `<g class="participant participant-head"><rect x="49.5" y="50" width="63" height="28" fill="#000080" stroke="${line}"/>` +
    `<text x="56.5" y="68.2" font-size="14" fill="${text}">Web App</text></g>` +
    `<g class="participant participant-head"><rect x="122.5" y="50" width="28" height="28" fill="${defaultFill}" stroke="${line}"/>` +
    `<text x="129.5" y="68.2" font-size="14" fill="${text}">DB</text></g>` +
    `<g class="participant participant-head"><rect x="49.5" y="90" width="63" height="28" fill="#87CEEB" stroke="${line}"/>` +
    `<text x="56.5" y="108.2" font-size="14" fill="${text}">Sky</text></g>` +
    `<g class="message"><text x="29" y="102.4" font-size="13" fill="${text}">hello</text></g>` +
    `<g class="participant participant-head"><rect x="5" y="130" width="63" height="28" fill="#87CEEB"/>` +
    `<text x="10" y="148" font-size="14" fill="#FF0000">explicit</text></g>` +
    `<path d="M141.5,120 L141.5,144 L204.5,144 L204.5,130 L194.5,120 L141.5,120" fill="${noteFill}"/>` +
    `<text x="147.5" y="136.4" font-size="13" fill="${text}">a note</text>` +
    `<rect x="0" y="200" width="30" height="20" fill="#00000000"/><text x="5" y="215" font-size="13" fill="${text}">free</text>` +
    `</g></svg>`
  );
}
const LIGHT = { text: "#000000", defaultFill: "#E2E2F0", noteFill: "#FEFFDD", line: "#181818" };
const DARK = { text: "#FFFFFF", defaultFill: "#222222", noteFill: "#714137", line: "#E7E7E7" };

function fills(svgText) {
  const doc = document.implementation.createHTMLDocument("");
  doc.body.innerHTML = svgText;
  return Object.fromEntries([...doc.querySelectorAll("text")].map((t) => [t.textContent, t.getAttribute("fill")]));
}

describe("diagram text contrast", () => {
  it("light theme: white text on a dark custom fill, the rest untouched", () => {
    const f = fills(fixSvgTextContrast(diagram("light", LIGHT), "light"));
    expect(f["Web App"]).toBe("#FFFFFF"); // navy
    expect(f.Sky).toBe("#000000"); // skyblue was readable already
    expect(f.DB).toBe("#000000"); // theme default fill
    expect(f["a note"]).toBe("#000000");
  });

  it("dark theme: black text on a light custom fill, the rest untouched", () => {
    const f = fills(fixSvgTextContrast(diagram("dark", DARK), "dark"));
    expect(f.Sky).toBe("#000000"); // skyblue
    expect(f["Web App"]).toBe("#FFFFFF"); // navy was readable already
    expect(f.DB).toBe("#FFFFFF");
    expect(f["a note"]).toBe("#FFFFFF");
  });

  it("keeps explicit author colours and text outside any filled shape", () => {
    for (const [theme, set] of [["light", LIGHT], ["dark", DARK]]) {
      const f = fills(fixSvgTextContrast(diagram(theme, set), theme));
      expect(f.explicit).toBe("#FF0000");
      expect(f.hello).toBe(set.text); // arrow label
      expect(f.free).toBe(set.text); // over a transparent rect only
    }
  });

  it("every text over a shape reaches the WCAG AA ratio in both themes", () => {
    for (const [theme, set] of [["light", LIGHT], ["dark", DARK]]) {
      const doc = document.implementation.createHTMLDocument("");
      doc.body.innerHTML = fixSvgTextContrast(diagram(theme, set), theme);
      for (const g of doc.querySelectorAll("g.participant")) {
        const rect = g.querySelector("rect");
        const text = g.querySelector("text");
        if (text.textContent === "explicit") continue;
        expect(contrast(parseColor(rect.getAttribute("fill")), parseColor(text.getAttribute("fill")))).toBeGreaterThanOrEqual(4.5);
      }
    }
  });

  it("does not recolour a label that only starts at the edge of a diamond (activity branch label)", () => {
    const svg = `<svg><polygon points="50,10 90,30 50,50 10,30" fill="#000080"/>` +
      `<text x="90" y="28" font-size="11" fill="#000000">no</text>` +
      `<text x="40" y="34" font-size="11" fill="#000000">in</text>` +
      `<text x="12" y="14" font-size="11" fill="#000000">corner</text></svg>`;
    const f = fills(fixSvgTextContrast(svg, "light"));
    expect(f.no).toBe("#000000"); // outside the fill: stays readable on the page background
    expect(f.in).toBe("#FFFFFF");
    expect(f.corner).toBe("#000000"); // inside the bounding box, outside the diamond
  });

  it("narrow glyphs: the width estimate never pushes the end of the text out of its shape", () => {
    // 20 narrow characters in a box sized by the engine to the real (small) width
    const svg = `<svg><rect x="0" y="0" width="62" height="28" fill="#000080"/>` +
      `<text x="7" y="18" font-size="14" fill="#000000">${"i".repeat(20)}</text></svg>`;
    expect(fills(fixSvgTextContrast(svg, "light"))["i".repeat(20)]).toBe("#FFFFFF");
    const anchored = `<svg><rect x="0" y="0" width="62" height="28" fill="#000080"/>` +
      `<text x="31" y="18" font-size="14" text-anchor="middle" fill="#000000">${"i".repeat(20)}</text></svg>`;
    expect(fills(fixSvgTextContrast(anchored, "light"))["i".repeat(20)]).toBe("#FFFFFF");
  });

  it("leaves text on a translucent fill alone (its real colour depends on what is behind)", () => {
    const svg = `<svg><rect x="0" y="0" width="80" height="30" fill="#00000080"/><text x="5" y="20" font-size="14" fill="#000000">note</text></svg>`;
    expect(fills(fixSvgTextContrast(svg, "light")).note).toBe("#000000");
    const over = `<svg><rect x="0" y="0" width="80" height="30" fill="#000080"/><rect x="0" y="0" width="80" height="30" fill="#FFFFFF80"/><text x="5" y="20" font-size="14" fill="#000000">t</text></svg>`;
    expect(fills(fixSvgTextContrast(over, "light")).t).toBe("#000000");
  });

  it("leaves a gradient fill alone and survives a svg without shapes", () => {
    const grad = `<svg><rect x="0" y="0" width="50" height="50" fill="url(#g)"/><text x="5" y="20" font-size="14" fill="#000000">t</text></svg>`;
    expect(fills(fixSvgTextContrast(grad, "light")).t).toBe("#000000");
    expect(fixSvgTextContrast("<p>no svg</p>", "light")).toBe("<p>no svg</p>");
  });

  it("colour helpers", () => {
    expect(parseColor("#fff")).toMatchObject({ r: 255, g: 255, b: 255, a: 1 });
    expect(parseColor("#00000000").a).toBe(0);
    expect(parseColor("rgb(1, 2, 3)")).toMatchObject({ r: 1, g: 2, b: 3 });
    expect(parseColor("url(#x)")).toBeNull();
    expect(readableOn(parseColor("#000080"))).toBe("#FFFFFF");
    expect(readableOn(parseColor("#87CEEB"))).toBe("#000000");
  });
});
