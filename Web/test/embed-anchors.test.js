// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { render } from "./helpers.js";

const note = "# Sekce\n\n## Sekce\n\nText ^blk\n\n[skok](#sekce) [[#Sekce]] [[#^blk]] a poznámka[^1]\n\n[^1]: pata\n";
const env = { links: { N: "n.md", M: "m.md" }, notes: { "n.md": note, "m.md": note } };

function doc(html) {
  const d = document.implementation.createHTMLDocument("t");
  d.body.innerHTML = html;
  return d;
}

describe("anchors inside transcluded notes", () => {
  const html = render("# Sekce\n\n[nahoru](#sekce) [[#Sekce]]\n\n![[N]]\n\n![[M]]\n", env);
  const d = doc(html);

  it("every id in the document is unique", () => {
    const ids = [...d.querySelectorAll("[id]")].map((e) => e.id);
    expect(ids.length).toBeGreaterThan(8);
    expect(new Set(ids).size).toBe(ids.length);
  });

  it("headings of an embed are prefixed and numbered per embed", () => {
    expect(d.getElementById("embed-1-sekce")).not.toBeNull();
    expect(d.getElementById("embed-1-sekce-1")).not.toBeNull(); // second heading of the same name inside the embed
    expect(d.getElementById("embed-2-sekce")).not.toBeNull();
    expect(d.getElementById("sekce")).not.toBeNull(); // the including note keeps its own
  });

  it("links inside an embed point to the embed's own anchors, those of the parent stay", () => {
    const own = (sel, root) => [...root.querySelectorAll(sel)].map((a) => a.getAttribute("href"));
    const parent = d.body.querySelector("p");
    expect(own("a", parent)).toEqual(["#sekce", "#sekce"]);
    const embed1 = d.querySelectorAll(".transclusion")[0];
    const hrefs = own("a", embed1).filter((h) => h.startsWith("#") && !h.startsWith("#fn"));
    expect(hrefs).toEqual(["#embed-1-sekce", "#embed-1-sekce", "#embed-1-block-blk"]);
    for (const h of hrefs) expect(d.getElementById(h.slice(1))).not.toBeNull();
  });

  it("block ids and footnotes of an embed are unique too", () => {
    expect(d.getElementById("embed-1-block-blk")).not.toBeNull();
    expect(d.getElementById("embed-2-block-blk")).not.toBeNull();
    expect(d.querySelectorAll('[id^="fn-embed-"]').length).toBe(2);
  });
});
