// @vitest-environment jsdom
// A name is one name composed or decomposed. The host gives the keys of `env.links` in NFC and the paths as the
// disk has them; the text of the note may be written in either form.
import { describe, expect, it } from "vitest";
import { render } from "./helpers.js";

const NFC = "Jard\u00edn";
const NFD = "Jardi\u0301n";

function dom(html) {
  const root = document.createElement("div");
  root.innerHTML = html;
  return root;
}

describe.each([
  ["composed", NFC],
  ["decomposed", NFD],
])("a name typed %s", (_form, typed) => {
  const env = {
    links: { [NFC]: `${NFD}.md`, [NFC.toLowerCase()]: `${NFD}.md`, [`Fotos/${NFC}.png`]: `Fotos/${NFD}.png` },
    notes: { [`${NFD}.md`]: `# ${NFD}\n\nTexto\n` },
  };

  it("finds the note, in any letter case, with the path of the disk", () => {
    const links = dom(render(`[[${typed}]] [[${typed}|otro]] [[${typed.toUpperCase()}]]`, env)).querySelectorAll("a");
    expect([...links].map((a) => a.dataset.path)).toEqual([`${NFD}.md`, `${NFD}.md`, `${NFD}.md`]);
  });

  it("finds the embedded note, its heading and the picture", () => {
    const root = dom(render(`![[${typed}#${typed}]]\n\n![[Fotos/${typed}.png]]\n`, env));
    expect(root.querySelector(".unresolved")).toBeNull();
    expect(root.querySelector(".transclusion").textContent).toContain("Texto");
    expect(root.querySelector("img").dataset.path).toBe(`Fotos/${NFD}.png`);
  });

  it("links to a heading of the note", () => {
    for (const heading of [NFC, NFD]) {
      const root = dom(render(`# ${heading}\n\n[[#${typed}]] [x](#${typed.toLowerCase()})\n`));
      const id = root.querySelector("h1").id;
      for (const a of root.querySelectorAll("p a")) expect(decodeURIComponent(a.getAttribute("href"))).toBe(`#${id}`);
    }
  });
});
