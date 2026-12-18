// @vitest-environment jsdom
// A CSV file embedded in a note (docs/22 "Data ze souboru CSV"): the host gives the page the table of the file as the
// text of a note at `<path>.n62csv.md`; the comment above the embed gives the table its directives.
import { describe, expect, it } from "vitest";
import { readValue } from "../src/plugins/tabletypes.js";
import { render } from "./helpers.js";

const KEY = "data/sales.csv.n62csv.md";
const table = "| date | qty | price |\n| --- | --- | --- |\n| 2026-01-02 | 3 | 1234,5 |\n| 2026-01-01 | 1 | 10 |\n";
const env = {
  notePath: "Note.md",
  links: { "data/sales.csv": KEY },
  notes: { [KEY]: table },
  noteLinks: {},
};
const comment = "<!-- table decimal: ,\n-\nnumber(0), sum\nmoney(CZK), sum, sort 1:desc\n-->\n";

function dom(html) {
  const root = document.createElement("div");
  root.innerHTML = html;
  return root;
}

describe("embedded CSV file", () => {
  it("draws the file as a table, as a block", () => {
    const root = dom(render("![[data/sales.csv]]\n", env));
    expect(root.querySelector("div.transclusion.csv-embed[data-path='" + KEY + "'] table")).not.toBeNull();
    expect(root.querySelectorAll("tbody tr")).toHaveLength(2);
    expect(root.querySelector("p")).toBeNull();
  });

  it("draws `![](file.csv)` the same way, found by its path", () => {
    const root = dom(render("![](data/sales.csv)\n", { ...env, links: {} }));
    expect(root.querySelector(".csv-embed table")).not.toBeNull();
    expect(root.querySelector("img")).toBeNull();
  });

  it("shows a file without a text as a missing embed", () => {
    const wiki = dom(render("![[data/none.csv]]\n", env));
    expect(wiki.querySelector(".unresolved")).not.toBeNull();
    const image = dom(render("![](data/none.csv)\n", env));
    expect(image.querySelector(".unresolved.embed")).not.toBeNull();
    expect(image.querySelector("img")).toBeNull();
  });

  it("takes the directives of the comment right above the embed, with `decimal: ,`", () => {
    const html = render(`${comment}![[data/sales.csv]]\n`, env);
    const root = dom(html);
    const cellsOf = (row) => [...root.querySelectorAll("tbody tr")[row].children];
    // sorted by the money column, descending: 1234,5 first, and read with the comma
    expect(cellsOf(0)[2].getAttribute("data-n62-value")).toBe("1234.5");
    expect(cellsOf(0)[2].getAttribute("data-n62-type")).toBe("money");
    expect(cellsOf(1)[2].getAttribute("data-n62-value")).toBe("10");
    expect(root.querySelector("tfoot")).not.toBeNull();
    // the comment stays a hidden comment of the note
    expect(html.startsWith("<!-- table")).toBe(true);
  });

  it("works for the image form too", () => {
    const root = dom(render(`${comment}![](data/sales.csv)\n`, { ...env, links: {} }));
    expect(root.querySelectorAll("tbody tr")[0].children[2].getAttribute("data-n62-value")).toBe("1234.5");
  });

  it("reads the escaped values of the table of a CSV file (punctuation is escaped there)", () => {
    const escaped = "| date | price |\n| --- | --- |\n| 2026\\-01\\-02 | 1234\\,5 |\n| 2026\\-01\\-01 | 10 |\n";
    const root = dom(render(`${comment}![[data/sales.csv]]\n`, { ...env, notes: { [KEY]: escaped } }));
    const first = root.querySelectorAll("tbody tr")[0].children;
    expect(first[1].getAttribute("data-n62-value")).toBe("1234.5");
    expect(first[0].getAttribute("data-n62-bad")).toBeNull();
    expect(root.querySelector(".n62-unreadable")).toBeNull();
  });

  it("an image written in another case is found by the path the host names", () => {
    const withLink = { ...env, links: { "data/SALES.csv": KEY } };
    const root = dom(render("![](data/SALES.csv)\n", withLink));
    expect(root.querySelector(".csv-embed table")).not.toBeNull();
  });

  it("does not take a comment that is not right above the embed", () => {
    const root = dom(render(`${comment}\n![[data/sales.csv]]\n`, env));
    expect(root.querySelector("[data-n62-type]")).toBeNull();
  });

  it("without directives all columns are text", () => {
    const root = dom(render("![[data/sales.csv]]\n", env));
    expect(root.querySelector("[data-n62-type]")).toBeNull();
    expect(root.querySelector("tfoot")).toBeNull();
  });

  it("`decimal: ,` is not used for a table of the note", () => {
    const src = "<!-- table decimal: ,\n-\nnumber\n-->\n| a | b |\n|---|---|\n| x | 1,5 |\n";
    const root = dom(render(src));
    expect(root.querySelector("[data-n62-type]")).toBeNull();
    expect(root.querySelector(".n62-unreadable")).not.toBeNull(); // `1,5` is read with the point, as without `decimal`
  });

  describe("instructions in the file", () => {
    const fileComment = "<!-- table decimal: ,\n-\nnumber(0), sum\nmoney(CZK), sum, sort 1:desc\n-->\n";
    const withFile = { ...env, notes: { [KEY]: fileComment + table } };

    it("takes them from the file when the note has no comment", () => {
      const root = dom(render("![[data/sales.csv]]\n", withFile));
      const first = root.querySelectorAll("tbody tr")[0].children;
      expect(first[2].getAttribute("data-n62-value")).toBe("1234.5");
      expect(root.querySelector("tfoot")).not.toBeNull();
    });

    it("the comment of the note replaces the column lines of the file whole, `decimal` comes from the file", () => {
      const note = "<!-- table\n-\n-\nmoney(CZK), sort 1:asc\n-->\n";
      const root = dom(render(`${note}![[data/sales.csv]]\n`, withFile));
      const rows = root.querySelectorAll("tbody tr");
      // sorted ascending by the note, the number column has no type (the file's `number(0)` is gone), no summary
      expect(rows[0].children[2].getAttribute("data-n62-value")).toBe("10");
      expect(rows[0].children[1].getAttribute("data-n62-type")).toBeNull();
      expect(root.querySelector("tfoot")).toBeNull();
    });

    it("`decimal` of the note wins, and the file's is used when the note has none", () => {
      const point = "| a | b |\n| --- | --- |\n| x | 1,5 |\n";
      const noComma = { ...env, notes: { [KEY]: "<!-- table\n-\nnumber\n-->\n" + point } };
      const cell = (html) => dom(html).querySelector("tbody tr").children[1];
      expect(cell(render("<!-- table\n-\nnumber\n-->\n![[data/sales.csv]]\n", noComma)).getAttribute("data-n62-type")).toBeNull();
      const fileComma = { ...env, notes: { [KEY]: "<!-- table decimal: ,\n-\nnumber\n-->\n" + point } };
      expect(cell(render("<!-- table\n-\nnumber\n-->\n![[data/sales.csv]]\n", fileComma)).getAttribute("data-n62-value")).toBe("1.5");
    });

    it("reads the instructions of a CSV file shown as a tab (the note path is the file)", () => {
      const root = dom(render(fileComment + table, { notePath: "data/sales.csv", links: {}, notes: {}, noteLinks: {} }));
      expect(root.querySelectorAll("tbody tr")[0].children[2].getAttribute("data-n62-value")).toBe("1234.5");
    });
  });

  it("the comma is the decimal separator, the point and a thousands separator are not accepted", () => {
    const money = { type: "money", currency: "CZK" };
    expect(readValue(money, "1234,5", true)).toEqual({ value: "1234.5" });
    expect(readValue(money, "-3", true)).toEqual({ value: "-3" });
    expect(readValue(money, "1.5", true)).toEqual({ bad: true });
    expect(readValue(money, "1.234,5", true)).toEqual({ bad: true });
    expect(readValue({ type: "percent" }, "12,5 %", true)).toEqual({ value: "12.5" });
    expect(readValue({ type: "number" }, "1,5", false)).toEqual({ bad: true });
  });

  it("an embed of a CSV in an embedded note and a link to the file keep working", () => {
    const root = dom(render("[[data/sales.csv]]\n", env));
    expect(root.querySelector("a.wikilink")).not.toBeNull();
    expect(root.querySelector(".csv-embed")).toBeNull();
  });
});
