// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { lineSort, lineSummary, summarize, summaryUsable } from "../src/plugins/tablecalc.js";
import { LIMIT_ROWS } from "../src/plugins/tabletypes.js";
import { markOverdue } from "../src/hydrate.js";
import { render } from "./helpers.js";

const withTypes = (lines, body) => `<!-- table\n${lines.join("\n")}\n-->\n${body}`;
const cs = { locale: "cs-CZ", "table.summary.sum": "Součet" };

function hydrated(src, labels = cs) {
  const root = document.createElement("div");
  root.innerHTML = render(src);
  markOverdue(root, "2026-12-17", "", labels);
  return root;
}
const column = (root, n) => [...root.querySelectorAll("tbody tr")].map((r) => r.children[n].textContent);
const foot = (root) => [...root.querySelectorAll("tfoot td")].map((td) => td.textContent.replace(/\s+/g, " ").trim());
const nbsp = (s) => s.replace(/[\u00a0\u202f]/g, " ");

describe("pokyny řazení a souhrnu", () => {
  it("čte řazení a souhrn, neplatné přeskočí", () => {
    expect(lineSort("number, sort 2:desc")).toEqual({ priority: 2, desc: true });
    expect(lineSort("SORT 1")).toEqual({ priority: 1, desc: false });
    expect(lineSort("sort 3:asc")).toEqual({ priority: 3, desc: false });
    for (const bad of ["sort", "sort x", "sort 1:up", "sort1", "-"]) expect(lineSort(bad)).toBeNull();
    expect(lineSummary("money(CZK), SUM")).toBe("sum");
    expect(lineSummary("avg, sum")).toBe("avg");
    expect(lineSummary("total")).toBeNull();
  });

  it("zná použitelné kombinace", () => {
    expect(summaryUsable("sum", { type: "number" })).toBe(true);
    expect(summaryUsable("sum", { type: "date" })).toBe(false);
    expect(summaryUsable("avg", null)).toBe(false);
    expect(summaryUsable("min", { type: "date" })).toBe(true);
    expect(summaryUsable("count", null)).toBe(true);
  });

  it("sčítá desetinná čísla přesně", () => {
    const cells = ["0.1", "0.2"].map((value) => ({ kind: "ok", value }));
    expect(summarize("sum", { type: "number" }, cells)).toEqual({ type: "number", value: "0.3" });
    expect(summarize("avg", { type: "number" }, cells)).toEqual({ type: "number", value: "0.15" });
    expect(summarize("avg", { type: "number" }, [])).toBeNull();
    expect(summarize("sum", { type: "number" }, [])).toEqual({ type: "number", value: "0" });
    expect(summarize("avg", { type: "number" }, [1, 2, 2].map((value) => ({ kind: "ok", value: String(value) })))).toEqual({ type: "number", value: "1.67" });
    expect(summarize("sum", { type: "number" }, ["-1.5", "0.5"].map((value) => ({ kind: "ok", value })))).toEqual({ type: "number", value: "-1.0" });
  });
});

describe("řazení", () => {
  const rows = (cells) => `| t |\n|---|\n${cells.map((c) => `| ${c} |`).join("\n")}\n`;

  it("řadí čísla podle hodnoty, ne podle textu", () => {
    const root = hydrated(withTypes(["number, sort 1"], rows(["10", "9", "100", "-5"])));
    expect(column(root, 0).map((t) => t.replace(/\s/g, ""))).toEqual(["-5", "9", "10", "100"]);
  });

  it("sestupně, prázdné a nečitelné jdou na konec v obou směrech", () => {
    for (const [dir, expected] of [["asc", ["1", "3", "", "x"]], ["desc", ["3", "1", "", "x"]]]) {
      const root = hydrated(withTypes([`number, sort 1:${dir}`], rows(["x", "3", "", "1"])));
      const out = column(root, 0);
      expect(out.slice(0, 2)).toEqual(expected.slice(0, 2));
      expect(out.slice(2).sort()).toEqual(["", "x"]);
    }
  });

  it("řadí text podle locale bez ohledu na velikost písmen a je stabilní", () => {
    const src = withTypes(["sort 1"], "| t | n |\n|---|---|\n| b | 1 |\n| A | 2 |\n| a | 3 |\n| C | 4 |\n");
    const root = hydrated(src);
    expect(column(root, 0)).toEqual(["A", "a", "b", "C"]);
    expect(column(root, 1)).toEqual(["2", "3", "1", "4"]);
  });

  it("řadí podle viditelného textu, ne podle značek Markdownu", () => {
    const root = hydrated(withTypes(["sort 1"], rows(["**Zebra**", "Apple", "[Mango](https://example.com)"])));
    expect(column(root, 0)).toEqual(["Apple", "Mango", "Zebra"]);
  });

  it("řadí podle zobrazeného názvu wikilinku, aliasu, kódu, tagu a zvýraznění", () => {
    const wiki = hydrated(withTypes(["sort 1"], rows(["Apple", "[[Zebra]]"])));
    expect(column(wiki, 0)).toEqual(["Apple", "Zebra"]);
    const alias = hydrated(withTypes(["sort 1"], rows(["[[Zebra\\|Banana]]", "Cherry", "[[Apple\\|Zed]]"])));
    expect(column(alias, 0)).toEqual(["Banana", "Cherry", "Zed"]);
    const mixed = hydrated(withTypes(["sort 1"], rows(["z *Zeta*", "`b` code", "#tag", "_Alpha_ x", "[odkaz](https://example.com) a"])));
    expect(column(mixed, 0)).toEqual(["#tag", "Alpha x", "b code", "odkaz a", "z Zeta"]);
  });

  it("prázdný bool jde na konec", () => {
    const root = hydrated(withTypes(["bool, sort 1"], "| t | k |\n|---|---|\n| | e |\n| y | y |\n| n | n |\n"));
    expect(column(root, 1)).toEqual(["n", "y", "e"]);
  });

  it("průměr má přesnost sloupce", () => {
    const root = hydrated(withTypes(["number(4), avg"], rows(["1", "0", "0"])));
    expect(nbsp(foot(root)[0])).toBe("Average 0,3333");
  });

  it("průměr se zaokrouhlí jednou, na přesnost sloupce", () => {
    const root = hydrated(withTypes(["number(1), avg"], rows(["1", ...Array(20).fill("0")])));
    expect(nbsp(foot(root)[0])).toBe("Average 0,0");
  });

  it("vstup s více desetinnými místy než sloupec nespadne a zaokrouhlí jednou", () => {
    const one = (src, labels) => nbsp(foot(hydrated(src, labels))[0]);
    expect(one(withTypes(["number(1), avg"], rows(["1.25"])))).toBe("Average 1,3");
    expect(one(withTypes(["number(1), avg"], rows(["-1.25"])))).toBe("Average -1,3");
    expect(one(withTypes(["number(0), avg"], rows(["1.5", "2.5"])))).toBe("Average 2");
    expect(one(withTypes(["number(0), avg"], rows(["-1.5", "-2.5"])))).toBe("Average -2");
    expect(one(withTypes(["money(CZK, 0), avg"], rows(["10.49", "10.49"])))).toBe("Average 10 Kč");
    expect(one(withTypes(["percent(0), avg"], rows(["0.4", "0.4"])))).toBe("Average 0 %");
    expect(one(withTypes(["number(1), sum"], rows(["1.25", "1.25"])))).toBe("Součet 2,5");
    expect(one(withTypes(["number(1), min"], rows(["-1.25", "3.333"])))).toBe("Minimum -1,3");
    expect(one(withTypes(["number(1), max"], rows(["-1.25", "3.333"])))).toBe("Maximum 3,3");
  });

  it("dlouhý sloupec nepadne na limitu argumentů", () => {
    const cells = Array.from({ length: 150000 }, () => ({ kind: "ok", value: "1.5" }));
    expect(summarize("sum", { type: "number" }, cells)).toEqual({ type: "number", value: "225000.0" });
  });

  it("priorita řeší shody, shodná priorita jde zleva", () => {
    const src = withTypes(["sort 2", "sort 1:desc"], "| a | b |\n|---|---|\n| x | 1 |\n| y | 2 |\n| x | 2 |\n| y | 1 |\n");
    const root = hydrated(src);
    expect(column(root, 1)).toEqual(["2", "2", "1", "1"]);
    expect(column(root, 0)).toEqual(["x", "y", "x", "y"]);
    const same = hydrated(withTypes(["sort 1", "sort 1"], "| a | b |\n|---|---|\n| b | 1 |\n| a | 2 |\n| a | 1 |\n"));
    expect(column(same, 0)).toEqual(["a", "a", "b"]);
    expect(column(same, 1)).toEqual(["1", "2", "1"]);
  });

  it("řadí data i s časem a bool ne před ano", () => {
    const d = hydrated(withTypes(["date, sort 1:desc"], rows(["2026-12-01", "2026-12-01 09:30", "2026-12-02"])));
    expect(column(d, 0).length).toBe(3);
    expect(d.querySelectorAll("tbody td")[0].dataset.n62Value).toBe("2026-12-02");
    const b = hydrated(withTypes(["bool, sort 1"], rows(["y", "n", "1", "0"])));
    expect([...b.querySelectorAll("tbody .n62-bool")].map((e) => e.getAttribute("aria-checked"))).toEqual(["false", "false", "true", "true"]);
  });

  it("tabulku se spojenými řádky neřadí a text se nemění", () => {
    const src = withTypes(["-", "sort 1"], "| a | b |\n|---|---|\n| z | 2 |\n| ^^ | 1 |\n| y | 0 |\n");
    const root = hydrated(src);
    expect(root.querySelectorAll("tbody tr")[0].lastElementChild.textContent).toBe("2");
    expect(root.querySelectorAll("tbody tr")[2].lastElementChild.textContent).toBe("0");
  });

  it("řadí všechny řádky před limitem", () => {
    const body = ["| n |", "|---|"];
    for (let i = 0; i <= LIMIT_ROWS; i++) body.push(`| ${LIMIT_ROWS - i} |`);
    const root = hydrated(withTypes(["number(raw), sort 1"], body.join("\n") + "\n"));
    expect(root.querySelectorAll("tbody tr").length).toBe(LIMIT_ROWS);
    expect(column(root, 0)[0]).toBe("0");
    expect(column(root, 0)[LIMIT_ROWS - 1]).toBe(String(LIMIT_ROWS - 1));
  });
});

describe("souhrnný řádek", () => {
  const body = "| a | b | c | d |\n|---|---|---|---|\n| x | 1234.5 | 2026-12-01 | 12 ks |\n| y | 310 | 2026-11-20 | 5 |\n| | | | |\n";

  it("přidá tfoot s hodnotami ve formátu sloupce a popiskem", () => {
    const root = hydrated(withTypes(["count", "money(CZK), sum", "date, min", "number, avg"], body));
    expect(root.querySelectorAll("tfoot").length).toBe(1);
    expect(root.querySelector("table").lastElementChild.tagName).toBe("TFOOT");
    expect(foot(root).map(nbsp)).toEqual(["Count 2", "Součet 1 544,50 Kč", "Minimum 20. 11. 2026", "Average 5,00"]);
  });

  it("nepoužitelná kombinace nechá buňku prázdnou, bez použitelné funkce není tfoot", () => {
    const some = hydrated(withTypes(["sum", "number, sum"], body));
    expect(foot(some).slice(0, 2).map(nbsp)).toEqual(["", "Součet 1 544,5"]);
    expect(hydrated(withTypes(["sum", "date, avg"], body)).querySelector("tfoot")).toBeNull();
    expect(hydrated(withTypes(["number"], body)).querySelector("tfoot")).toBeNull();
  });

  it("počítá všechny řádky i nad limitem, nečitelné vynechá, count počítá neprázdné", () => {
    const lines = ["| n |", "|---|"];
    for (let i = 0; i < LIMIT_ROWS + 5; i++) lines.push("| 1 |");
    lines.push("| x |", "|  |");
    const root = hydrated(withTypes(["number(0), sum"], lines.join("\n") + "\n"));
    expect(root.querySelectorAll("tbody tr").length).toBe(LIMIT_ROWS);
    expect(nbsp(foot(root)[0])).toBe(`Součet ${String(LIMIT_ROWS + 5).replace(/^(\d)(\d{3})$/, "$1 $2")}`);
    const count = hydrated(withTypes(["count"], "| n |\n|---|\n| a |\n| x y |\n|  |\n"));
    expect(foot(count)).toEqual(["Count 2"]);
  });

  it("zachová zarovnání sloupce a dá číslům třídu n62-num", () => {
    const root = hydrated(withTypes(["number, sum"], "| n |\n|--:|\n| 1 |\n"));
    const td = root.querySelector("tfoot td");
    expect(td.className).toContain("n62-num");
    expect(td.getAttribute("style")).toContain("right");
  });

  it("řazení a souhrn spolu: souhrn se nepřeřadí", () => {
    const root = hydrated(withTypes(["number(raw), sort 1:desc, sum"], "| n |\n|---|\n| 1 |\n| 3 |\n| 2 |\n"));
    expect(column(root, 0)).toEqual(["3", "2", "1"]);
    expect(foot(root)).toEqual(["Součet 6"]);
  });
});
