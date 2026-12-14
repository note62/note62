// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { renderDot } from "../src/graphviz-loader.js";
import { contrast, fixMermaidTextContrast, fixSvgTextContrast, parseColor, readableOn } from "../src/diagram-contrast.js";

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

  it("leaves text alone on a fill made translucent by fill-opacity, opacity (also on an ancestor) or inline style", () => {
    const shape = (attrs, wrap = "") =>
      `<svg><g${wrap}><rect x="0" y="0" width="80" height="30" fill="#000080"${attrs}/><text x="5" y="20" font-size="14" fill="#000000">t</text></g></svg>`;
    // Graphviz: fillcolor="#00008080" is written as fill="#000080" fill-opacity="0.501961"
    expect(fills(fixSvgTextContrast(shape(' fill-opacity="0.501961"'), "light")).t).toBe("#000000");
    expect(fills(fixSvgTextContrast(shape(' opacity="0.5"'), "light")).t).toBe("#000000");
    expect(fills(fixSvgTextContrast(shape(' style="fill-opacity: 50%"'), "light")).t).toBe("#000000");
    expect(fills(fixSvgTextContrast(shape("", ' opacity="0.4"'), "light")).t).toBe("#000000");
    // fully opaque values still fix the text
    expect(fills(fixSvgTextContrast(shape(' fill-opacity="1" opacity="1"'), "light")).t).toBe("#FFFFFF");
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

  it("colour names of SVG are understood, transparent has no opacity", () => {
    expect(parseColor("navy")).toMatchObject({ r: 0, g: 0, b: 128, a: 1 });
    expect(parseColor("SkyBlue")).toMatchObject({ r: 135, g: 206, b: 235 });
    expect(parseColor("transparent").a).toBe(0);
    expect(parseColor("none")).toBeNull();
    expect(parseColor("constructor")).toBeNull();
  });

  it("text colour comes from the theme palette when it reads well, else black or white", () => {
    const navy = parseColor("navy");
    expect(readableOn(navy, { text: "#1d1d1f", background: "#ffffff" })).toBe("#ffffff");
    const sky = parseColor("skyblue");
    expect(readableOn(sky, { text: "#1d1d1f", background: "#ffffff" })).toBe("#1d1d1f");
    expect(readableOn(sky, { text: "#f2f2f7", background: "#1c1c1e" })).toBe("#1c1c1e");
    // neither theme colour reaches 4.5 on a mid grey: pure black or white
    expect(readableOn(parseColor("#808080"), { text: "#777777", background: "#888888" })).toBe("#000000");
    expect(readableOn(parseColor("#808080"))).toBe("#000000");
  });
});

// Trimmed from real Graphviz output (`node [style=filled]`), text colour = the theme text colour given to the engine.
function dot(text, fills) {
  return (
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 80"><g id="graph0" class="graph" transform="scale(1 1) rotate(0) translate(4 76)">` +
    `<polygon fill="transparent" stroke="transparent" points="-4,4 -4,-76 296,-76 296,4 -4,4"/>` +
    `<g id="node1" class="node"><title>a</title><ellipse fill="${fills[0]}" stroke="${text}" cx="30" cy="-30" rx="27" ry="18"/>` +
    `<text text-anchor="middle" x="30" y="-26.3" font-family="Helvetica,sans-Serif" font-size="14.00" fill="${text}">navy</text></g>` +
    `<g id="node2" class="node"><title>b</title><polygon fill="${fills[1]}" stroke="${text}" points="150,-48 90,-48 90,-12 150,-12 150,-48"/>` +
    `<text text-anchor="middle" x="120" y="-26.3" font-family="Helvetica,sans-Serif" font-size="14.00" fill="${text}">sky</text></g>` +
    `<g id="node3" class="node"><title>c</title><ellipse fill="none" stroke="${text}" cx="210" cy="-30" rx="27" ry="18"/>` +
    `<text text-anchor="middle" x="210" y="-26.3" font-family="Helvetica,sans-Serif" font-size="14.00" fill="${text}">plain</text></g>` +
    `<g id="node4" class="node"><title>d</title><polygon fill="${fills[0]}" stroke="${text}" points="296,-48 250,-48 250,-12 296,-12 296,-48"/>` +
    `<text text-anchor="middle" x="273" y="-26.3" font-family="Helvetica,sans-Serif" font-size="14.00" fill="red">own</text></g>` +
    `<g id="edge1" class="edge"><title>a-&gt;b</title><path fill="none" stroke="${text}" d="M57,-30 C70,-30 78,-30 90,-30"/>` +
    `<text text-anchor="middle" x="73" y="-34" font-family="Helvetica,sans-Serif" font-size="10.00" fill="${text}">edge</text></g>` +
    `</g></svg>`
  );
}
const GV = { light: { text: "#1d1d1f", background: "#ffffff" }, dark: { text: "#f2f2f7", background: "#1c1c1e" } };
const gv = (theme, fills) =>
  fills && fixSvgTextContrast(dot(GV[theme].text, fills), theme, { themeText: GV[theme].text, palette: GV[theme], root: "g.graph" });

describe("Graphviz text contrast", () => {
  it("light theme: a fill given by name gets the theme background as text, readable ones and the rest stay", () => {
    const f = fills(gv("light", ["navy", "skyblue"]));
    expect(f.navy).toBe("#ffffff"); // not a fixed #FFFFFF: the theme background
    expect(f.sky).toBe("#1d1d1f"); // readable already
    expect(f.plain).toBe("#1d1d1f"); // fill="none"
    expect(f.own).toBe("red"); // the author's fontcolor
    expect(f.edge).toBe("#1d1d1f"); // edge label outside any filled shape
  });

  it("dark theme: the theme text colour is replaced on a light fill by the dark background", () => {
    const f = fills(gv("dark", ["navy", "skyblue"]));
    expect(f.navy).toBe("#f2f2f7");
    expect(f.sky).toBe("#1c1c1e");
    expect(f.plain).toBe("#f2f2f7");
    expect(f.own).toBe("red");
    expect(f.edge).toBe("#f2f2f7");
  });

  it("a shape filled with the text colour itself (style=filled without fillcolor) stays readable", () => {
    const f = fills(gv("light", ["#1d1d1f", "#1d1d1f"]));
    expect(f.navy).toBe("#ffffff");
    expect(f.sky).toBe("#ffffff");
    expect(fills(gv("dark", ["#f2f2f7", "#f2f2f7"])).navy).toBe("#1c1c1e");
  });

  it("every text on a filled shape reaches the WCAG AA ratio in both themes, by name and by hex", () => {
    for (const theme of ["light", "dark"]) {
      for (const pair of [["navy", "skyblue"], ["#000080", "#87ceeb"], ["darkgreen", "gold"], ["white", "black"]]) {
        const doc = document.implementation.createHTMLDocument("");
        doc.body.innerHTML = gv(theme, pair);
        for (const g of doc.querySelectorAll("g.node")) {
          const shape = g.querySelector("ellipse, polygon");
          const text = g.querySelector("text");
          if (shape.getAttribute("fill") === "none" || text.textContent === "own") continue;
          expect(contrast(parseColor(shape.getAttribute("fill")), parseColor(text.getAttribute("fill")))).toBeGreaterThanOrEqual(4.5);
        }
      }
    }
  });

  it("the shared graph transform does not hide the shapes, but a nested transform does", () => {
    const nested = `<svg><g class="graph" transform="translate(4 40)"><g transform="translate(100 0)"><rect x="0" y="0" width="80" height="30" fill="navy"/></g>` +
      `<text x="5" y="20" font-size="14" fill="#1d1d1f">t</text></g></svg>`;
    expect(fills(fixSvgTextContrast(nested, "light", { themeText: "#1d1d1f", palette: GV.light, root: "g.graph" })).t).toBe("#1d1d1f");
    // without the root option the graph transform counts as a move and nothing is touched
    expect(fills(gv("light", ["navy", "navy"])).navy).toBe("#ffffff");
    expect(fills(fixSvgTextContrast(dot("#1d1d1f", ["navy", "navy"]), "light", { themeText: "#1d1d1f", palette: GV.light })).navy).toBe("#1d1d1f");
  });

  it("a gradient (or other non-colour) fill blocks the text: it is not compared with the background below", () => {
    const base = (fill) => `<svg><g class="graph"><rect x="0" y="0" width="200" height="100" fill="navy"/><ellipse cx="50" cy="50" rx="40" ry="20" fill="${fill}"/>` +
      `<text x="50" y="54" text-anchor="middle" font-size="14" fill="#1d1d1f">t</text></g></svg>`;
    const run = (fill) => fills(fixSvgTextContrast(base(fill), "light", { themeText: "#1d1d1f", palette: GV.light, root: "g.graph" })).t;
    expect(run("url(#node1_l_0)")).toBe("#1d1d1f");
    expect(run("url(#pattern)")).toBe("#1d1d1f");
    expect(run("currentColor")).toBe("#1d1d1f");
    expect(run("inherit")).toBe("#1d1d1f");
    expect(run("navy")).toBe("#ffffff"); // a plain colour still works
    // an inline style fill is read like the attribute
    const styled = base("white").replace('fill="white"', 'style="fill:url(#g)"');
    expect(fills(fixSvgTextContrast(styled, "light", { themeText: "#1d1d1f", palette: GV.light, root: "g.graph" })).t).toBe("#1d1d1f");
  });

  it("a visible shape that cannot be placed stops the fix of the whole diagram", () => {
    const svg = `<svg><rect x="0" y="0" width="100" height="40" fill="navy"/><path d="M0 0 a5 5 0 0 1 10 10" fill="#eeeeee"/>` +
      `<text x="5" y="20" font-size="14" fill="#000000">t</text></svg>`;
    expect(fills(fixSvgTextContrast(svg, "light")).t).toBe("#000000");
  });

  it("real Graphviz output: a gradient node on a dark graph background keeps its text, plain fills are still fixed", async () => {
    const src = 'digraph { bgcolor=navy; a [style=filled, fillcolor="white:lightyellow", label="grad"]; ' +
      'b [style=filled, fillcolor=navy, label="dark"]; c [style=filled, fillcolor="#00008080", label="half"] }';
    const svg = await renderDot(src, { text: "#1d1d1f" });
    expect(svg).toContain("url(#");
    const out = fills(fixSvgTextContrast(svg, "light", { themeText: "#1d1d1f", palette: GV.light, root: "g.graph" }));
    expect(out.grad).toBe("#1d1d1f");
    expect(out.dark).toBe("#ffffff");
    expect(out.half).toBe("#1d1d1f"); // translucent
  });

  it("an ellipse does not take the text that lies in its bounding box corner", () => {
    const svg = `<svg><ellipse cx="50" cy="50" rx="50" ry="20" fill="navy"/><text x="2" y="38" font-size="10" fill="#000000">corner</text></svg>`;
    expect(fills(fixSvgTextContrast(svg, "light")).corner).toBe("#000000");
  });
});

// jsdom does not apply a <style> inside an SVG, so the rules Mermaid scopes by the diagram id go to the page head
// here (the computed style is the same in a browser); inline styles are what `style A fill:...` produces.
function mermaid() {
  const label = (text, style = "") =>
    `<g class="label"><foreignObject width="40" height="20"><div xmlns="http://www.w3.org/1999/xhtml"><span class="nodeLabel"${style}>${text}</span></div></foreignObject></g>`;
  const node = (id, cls, rectStyle, inner) =>
    `<g class="node ${cls}" id="${id}"><rect class="basic label-container"${rectStyle} x="-30" y="-15" width="60" height="30"/>${inner}</g>`;
  return (
    `<svg id="mmd-1" xmlns="http://www.w3.org/2000/svg"><g>` +
    node("A", "default", ' style="fill:#000080;stroke:#333"', label("navy", ' style="color:#131300"')) +
    node("B", "default custom", "", label("class", ' style="color:#131300"')) +
    node("C", "default", "", label("plain", ' style="color:#131300"')) +
    node("D", "default", ' style="fill:#000080"', `<g class="label"><text class="nodeText" style="fill:#ffffff">svgtext</text></g>`) +
    node("E", "default", ' style="fill:#000080"', label("author", ' style="color:#ffd700"')) +
    `<g class="edgeLabel"><foreignObject width="40" height="20"><div xmlns="http://www.w3.org/1999/xhtml"><span class="edgeLabel" style="color:#131300">edge</span></div></foreignObject></g>` +
    `</g></svg>`
  );
}
function withPageStyle(css, fn) {
  const style = document.createElement("style");
  style.textContent = css;
  document.head.appendChild(style);
  try {
    return fn();
  } finally {
    style.remove();
  }
}
const CLASS_FILL = (color, base = "#ececff") => `#mmd-1 .custom>*{fill:${color}!important}#mmd-1 .node rect{fill:${base}}`;
function labelColors(svgText) {
  const doc = document.implementation.createHTMLDocument("");
  doc.body.innerHTML = svgText;
  return Object.fromEntries([...doc.querySelectorAll("span")].map((s) => [s.textContent, s.style.color || ""]));
}

describe("Mermaid text contrast", () => {
  const LIGHT_PALETTE = { text: "#1d1d1f", background: "#ffffff" };

  it("light theme: the label of a node with a dark custom fill (inline style, or class rule) gets the theme background", () => {
    const out = labelColors(withPageStyle(CLASS_FILL("#000080"), () => fixMermaidTextContrast(mermaid(), LIGHT_PALETTE)));
    expect(out.navy).toBe("rgb(255, 255, 255)");
    expect(out.class).toBe("rgb(255, 255, 255)");
    expect(out.plain).toBe("rgb(19, 19, 0)"); // theme fill #ececff, dark text: readable, untouched
    expect(out.edge).toBe("rgb(19, 19, 0)"); // outside a node
    expect(out.author).toBe("rgb(255, 215, 0)"); // gold on navy is readable: the author's colour stays
  });

  it("dark theme: a light custom fill gets the dark theme colour, text readable on the theme fill stays", () => {
    const svg = mermaid().replaceAll("#000080", "#87ceeb").replaceAll("#131300", "#f2f2f7").replace("#ffd700", "#000000");
    const out = labelColors(withPageStyle(CLASS_FILL("#87ceeb", "#1f2020"), () => fixMermaidTextContrast(svg, { text: "#f2f2f7", background: "#1c1c1e" })));
    expect(out.navy).toBe("rgb(28, 28, 30)");
    expect(out.class).toBe("rgb(28, 28, 30)");
    expect(out.author).toBe("rgb(0, 0, 0)"); // black on skyblue is readable
    expect(out.plain).toBe("rgb(242, 242, 247)"); // text readable on the theme fill is not touched
    expect(out.edge).toBe("rgb(242, 242, 247)");
  });

  it("SVG text with an explicit but readable fill is left alone, an unreadable one is fixed", () => {
    expect(fixMermaidTextContrast(mermaid(), LIGHT_PALETTE)).toContain('style="fill:#ffffff"');
    const bad = fixMermaidTextContrast(mermaid().replace("fill:#ffffff", "fill:#000090"), LIGHT_PALETTE);
    expect(bad).toMatch(/<text[^>]*style="[^"]*fill: ?rgb\(255, 255, 255\)/);
  });

  it("a node with a gradient layer next to a dark one is left alone", () => {
    const svg = `<svg id="mmd-1" xmlns="http://www.w3.org/2000/svg"><g class="node"><rect style="fill:#000080" width="60" height="30"/>` +
      `<rect style="fill:url(#grad)" width="60" height="30"/><g class="label"><foreignObject width="40" height="20"><div xmlns="http://www.w3.org/1999/xhtml"><span style="color:#131300">g</span></div></foreignObject></g></g></svg>`;
    expect(labelColors(fixMermaidTextContrast(svg, LIGHT_PALETTE)).g).toBe("rgb(19, 19, 0)");
  });

  it("returns the input unchanged when no text needs fixing, and leaves no scratch element behind", () => {
    const svg = `<svg id="mmd-2"><g class="node"><rect style="fill:#ffffff" x="0" y="0" width="5" height="5"/><text style="fill:#000000">x</text></g></svg>`;
    expect(fixMermaidTextContrast(svg, LIGHT_PALETTE)).toBe(svg);
    expect(fixMermaidTextContrast("<p>no svg</p>", LIGHT_PALETTE)).toBe("<p>no svg</p>");
    expect(document.body.children).toHaveLength(0);
  });
  it("a node of several fill layers (ER entity, class box) is left alone, a nested node is judged by its own fill", () => {
    const html = (c) => `<foreignObject width="40" height="20"><div xmlns="http://www.w3.org/1999/xhtml"><span style="color:${c}">%T</span></div></foreignObject>`;
    const row = (fill, text, c) => `<rect style="fill:${fill}" x="0" y="0" width="60" height="10"/><g class="label">${html(c).replace("%T", text)}</g>`;
    // dark box (mainBkg), light rows (rowOdd / rowEven), dark text on the rows
    const er = `<g class="node"><path style="fill:#1f2020" d="M0 0 L60 0 L60 40 L0 40 Z"/>${row("#ffffff", "odd", "#131300")}${row("#f0f0f0", "even", "#131300")}</g>`;
    // a cluster with a dark fill and a light node inside it (the node is a descendant)
    const nested = `<g class="cluster"><rect style="fill:#000080" width="90" height="60"/><g class="label">${html("#ffffff").replace("%T", "outer")}</g>` +
      `<g class="node"><rect style="fill:#ffffff" width="30" height="20"/><g class="label">${html("#131300").replace("%T", "inner")}</g></g></g>`;
    const svg = `<svg id="mmd-1" xmlns="http://www.w3.org/2000/svg"><g>${er}${nested}</g></svg>`;
    const out = labelColors(fixMermaidTextContrast(svg, LIGHT_PALETTE));
    expect(out.odd).toBe("rgb(19, 19, 0)");
    expect(out.even).toBe("rgb(19, 19, 0)");
    expect(out.outer).toBe("rgb(255, 255, 255)"); // readable on navy already
    expect(out.inner).toBe("rgb(19, 19, 0)"); // not compared with the navy of the cluster
  });
});
