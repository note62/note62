// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { lineType, readBool, readValue, LIMIT_COLS, LIMIT_ROWS } from "../src/plugins/tabletypes.js";
import { formatTableValue, markOverdue } from "../src/hydrate.js";
import { markOverdueIn } from "../src/hydrate.js";
import { render } from "./helpers.js";

const withTypes = (lines, body) => `<!-- table\n${lines.join("\n")}\n-->\n${body}`;
const body = "| a | b |\n|---|---|\n| x | 1234.5 |\n";
const cs = { locale: "cs-CZ" };

/** The rendered HTML as a DOM, hydrated with the labels. */
function hydrated(src, labels = cs) {
  const root = document.createElement("div");
  root.innerHTML = render(src);
  markOverdue(root, "2026-12-17", "", labels);
  return root;
}
const cells = (root, row = 0) => [...root.querySelectorAll("tbody tr")[row].children];

describe("type of a column from the directive line", () => {
  it("reads the types and their parameters", () => {
    expect(lineType("number")).toEqual({ type: "number" });
    expect(lineType("NUMBER(2)")).toEqual({ type: "number", digits: 2 });
    expect(lineType("number(raw)")).toEqual({ type: "number", raw: true });
    expect(lineType("money(czk)")).toEqual({ type: "money", currency: "CZK" });
    expect(lineType("money(CZK, 0), sum")).toEqual({ type: "money", currency: "CZK", digits: 0 });
    expect(lineType("percent(1)")).toEqual({ type: "percent", digits: 1 });
    expect(lineType("sum, date")).toEqual({ type: "date" });
    expect(lineType("bool")).toEqual({ type: "bool" });
  });

  it("skips what is invalid and takes the first valid type", () => {
    for (const bad of ["money(KČ)", "number(x)", "money", "money(CZK, x)", "date(1)", "text", "-", "number(", "percent(100)"]) {
      expect(lineType(bad)).toBeNull();
    }
    expect(lineType("number(x), date, bool")).toEqual({ type: "date" });
    expect(lineType("date, number")).toEqual({ type: "date" });
  });
});

describe("reading a value", () => {
  it("reads the machine forms", () => {
    expect(readValue({ type: "number" }, "-1234.5")).toEqual({ value: "-1234.5" });
    expect(readValue({ type: "percent" }, "15%")).toEqual({ value: "15" });
    expect(readValue({ type: "percent" }, "15 %")).toEqual({ value: "15" });
    expect(readValue({ type: "date" }, "2026-12-01")).toEqual({ value: "2026-12-01", time: "" });
    expect(readValue({ type: "date" }, "2026-12-01T09:30")).toEqual({ value: "2026-12-01", time: "09:30" });
    expect(readValue({ type: "date" }, "2026-12-01 09:30+01:00")).toEqual({ value: "2026-12-01", time: "09:30" });
    expect(readValue({ type: "number" }, "")).toEqual({ empty: true });
  });

  it("marks what cannot be read", () => {
    for (const [type, text] of [["number", "12 ks"], ["number", "1,5"], ["number", "1 234"], ["money", "1.2.3"], ["percent", "abc"], ["date", "31. 12."], ["date", "2026-02-30"], ["date", "2026-12-01 25:00"]]) {
      expect(readValue({ type }, text)).toEqual({ bad: true });
    }
  });

  it("knows the true words of bool, any case", () => {
    for (const t of ["1", "t", "Y", "yes", "TRUE"]) expect(readBool(t)).toBe(true);
    for (const t of ["0", "f", "n", "no", "false", "-", "", "ano", "x"]) expect(readBool(t)).toBe(false);
  });
});

describe("formatting by the locale", () => {
  it("writes numbers, money, percent and dates as the locale does", () => {
    const nb = "\u00a0";
    expect(formatTableValue("number", "1234.5", {}, cs)).toBe(`1${nb}234,5`);
    expect(formatTableValue("number", "1234.5", { digits: "2" }, cs)).toBe(`1${nb}234,50`);
    expect(formatTableValue("number", "2026", { digits: "raw" }, cs)).toBe("2026");
    expect(formatTableValue("money", "1234.5", { currency: "CZK" }, cs)).toBe(`1${nb}234,50${nb}Kč`);
    expect(formatTableValue("money", "1234.5", { currency: "CZK", digits: "0" }, cs)).toBe(`1${nb}235${nb}Kč`);
    expect(formatTableValue("percent", "15", {}, cs)).toBe(`15${nb}%`);
    expect(formatTableValue("date", "2026-12-01", {}, cs)).toMatch(/^1\.\s12\.\s2026$/);
    expect(formatTableValue("number", "1234.5", {}, { locale: "en-US" })).toBe("1,234.5");
    expect(formatTableValue("date", "2026-12-01", { time: "09:30" }, { locale: "en-US", hourCycle: "h23" })).toContain("09:30");
  });
});

describe("table with types", () => {
  it("keeps the text as written and carries the value without hydration", () => {
    const html = render(withTypes(["-", "number(2)"], body));
    expect(html).toContain('data-n62-type="number"');
    expect(html).toContain('data-n62-value="1234.5"');
    expect(html).toContain(">1234.5</td>");
  });

  it("formats typed cells and leaves a column without a type as text", () => {
    const root = hydrated(withTypes(["-", "money(CZK)"], "| a | b |\n|---|---|\n| 2026 | 1234.5 |\n"));
    const [text, money] = cells(root);
    expect(text.textContent).toBe("2026");
    expect(money.textContent).toBe("1\u00a0234,50\u00a0Kč");
    expect(money.classList.contains("n62-num")).toBe(true);
    expect(text.classList.contains("n62-num")).toBe(false);
  });

  it("does not infer a type from the cells", () => {
    const root = hydrated("| a |\n|---|\n| 1234.5 |\n| 2026-12-01 |\n");
    expect(root.querySelector("[data-n62-type]")).toBeNull();
    expect(cells(root)[0].textContent).toBe("1234.5");
  });

  it("marks an unreadable value and leaves the text, with a reason", () => {
    const root = hydrated(withTypes(["number"], "| n |\n|---|\n| 12 ks |\n| 5 |\n|  |\n"), { locale: "cs-CZ", "table.unreadable.number": "Nejde přečíst" });
    const [bad] = cells(root, 0);
    expect(bad.textContent).toBe("12 ks");
    expect(bad.classList.contains("n62-unreadable")).toBe(true);
    expect(bad.title).toBe("Nejde přečíst");
    expect(cells(root, 1)[0].textContent).toBe("5");
    expect(cells(root, 2)[0].classList.contains("n62-unreadable")).toBe(false);
  });

  it("a cell that is more than a value is unreadable", () => {
    const root = hydrated(withTypes(["number"], "| n |\n|---|\n| [1](https://example.com) |\n| **2** |\n"));
    expect(cells(root, 0)[0].classList.contains("n62-unreadable")).toBe(true);
    expect(cells(root, 1)[0].classList.contains("n62-unreadable")).toBe(true);
    expect(cells(root, 0)[0].querySelector("a")).not.toBeNull();
  });

  it("draws bool as a read-only box", () => {
    const root = hydrated(withTypes(["bool"], "| b |\n|---|\n| y |\n| N |\n| |\n| whatever |\n"));
    const checked = [0, 1, 2, 3].map((i) => cells(root, i)[0].querySelector(".n62-bool").getAttribute("aria-checked"));
    expect(checked).toEqual(["true", "false", "false", "false"]);
    // text, so the export to Word and copying keep it
    expect(cells(root, 0)[0].textContent).toBe("\u2611");
    expect(cells(root, 1)[0].textContent).toBe("\u2610");
  });

  it("does not round a number beyond double precision", () => {
    expect(formatTableValue("number", "9007199254740993", {}, { locale: "en-US" })).toBe("9,007,199,254,740,993");
    expect(formatTableValue("number", "0.12345678901234567890", {}, { locale: "en-US" })).toBe("0.12345678901234567890");
    expect(formatTableValue("percent", "12.5", {}, { locale: "en-US" })).toBe("12.5%");
    expect(formatTableValue("percent", "5", { digits: "0" }, { locale: "en-US" })).toBe("5%");
    expect(formatTableValue("percent", "-0.5", { digits: "1" }, { locale: "en-US" })).toBe("-0.5%");
  });

  it("keeps the text of a value Intl cannot format", () => {
    const long = "1." + "1".repeat(120);
    const root = hydrated(withTypes(["number"], "| n |\n|---|\n| " + long + " |\n"));
    expect(cells(root, 0)[0].textContent).toBe(long);
  });

  it("hydrates a notice that is a top-level node of an incremental update", () => {
    const root = document.createElement("div");
    root.innerHTML = render(withTypes(["-", "number", "date"], body));
    const notice = root.querySelector(".n62-table-notice");
    markOverdueIn([notice], "2026-12-17", "", { locale: "cs-CZ", "table.noticeExtra": "Posun" });
    expect(notice.textContent).toBe("Posun");
  });

  it("keeps the alignment of the separator row of its own", () => {
    const html = render(withTypes(["number"], "| n |\n|:--|\n| 1 |\n"));
    expect(html).toContain("text-align:left");
    expect(html).toContain("n62-num");
  });

  it("gives header cells of numeric columns the right alignment class", () => {
    const html = render(withTypes(["-", "percent"], body));
    expect(html).toMatch(/<th class="n62-num"[^>]*>b<\/th>/);
  });

  it("ignores typing of a table with merged rows and in a code block", () => {
    const merged = render(withTypes(["number", "number"], "| a | b |\n|---|---|\n| 1 | 2 |\n| ^^ | 3 |\n"));
    expect(merged).not.toContain("data-n62-type");
    const code = render("```\n<!-- table\nnumber\n-->\n| a |\n|---|\n| 1 |\n```\n");
    expect(code).not.toContain("data-n62-type");
  });

  it("an ordinary comment that is not right above the table does nothing", () => {
    const html = render("<!-- table\nnumber\n-->\n\n| a |\n|---|\n| 1 |\n");
    expect(html).not.toContain("data-n62-type");
  });

  it("works with width in the same lines", () => {
    const html = render(withTypes(["width(1)", "number(1), width(3)"], body));
    expect(html).toContain('data-n62-digits="1"');
    expect(html).toContain("colgroup");
  });
});

describe("warning about the lines of directives", () => {
  it("adds a notice when there are more lines than columns, and still renders the table", () => {
    const html = render(withTypes(["-", "number", "date"], body));
    expect(html).toContain('data-n62-notice="extra"');
    expect(html).toContain('data-n62-type="number"');
    const root = hydrated(withTypes(["-", "number", "date"], body), { locale: "cs-CZ", "table.noticeExtra": "Posunuté pokyny" });
    expect(root.querySelector(".n62-table-notice").textContent).toBe("Posunuté pokyny");
  });

  it("is quiet with fewer lines or exactly as many", () => {
    expect(render(withTypes(["-"], body))).not.toContain("n62-table-notice");
    expect(render(withTypes(["-", "number"], body))).not.toContain("n62-table-notice");
  });
});

describe("size limit", () => {
  const big = (rows, cols) => {
    const head = "|" + Array.from({ length: cols }, (_, i) => ` h${i} `).join("|") + "|\n";
    const sep = "|" + Array.from({ length: cols }, () => "---").join("|") + "|\n";
    const row = "|" + Array.from({ length: cols }, (_, i) => ` ${i} `).join("|") + "|\n";
    return head + sep + row.repeat(rows);
  };

  it("shows at most 1000 rows and tells the total", () => {
    const html = render(big(LIMIT_ROWS + 5, 2));
    expect((html.match(/<tr[ >]/g) || []).length).toBe(LIMIT_ROWS + 1);
    expect(html).toContain('data-n62-notice="limit" data-n62-rows="1005" data-n62-cols="2"');
  });

  it("shows at most 100 columns", () => {
    const html = render(big(2, LIMIT_COLS + 3));
    expect((html.match(/<th[ >]/g) || []).length).toBe(LIMIT_COLS);
    expect((html.match(/<td[ >]/g) || []).length).toBe(LIMIT_COLS * 2);
    expect(html).toContain(`data-n62-cols="${LIMIT_COLS + 3}"`);
  });

  it("clips a merged cell that crosses the column limit", () => {
    const cols = LIMIT_COLS + 1;
    const head = "|" + Array.from({ length: cols }, (_, i) => ` h${i} `).join("|") + "|\n";
    const sep = "|" + Array.from({ length: cols }, () => "---").join("|") + "|\n";
    // 99 ordinary cells and one cell over the last two columns (an empty cell after it merges it)
    const row = "|" + Array.from({ length: LIMIT_COLS - 1 }, (_, i) => ` c${i} `).join("|") + "| wide ||\n";
    const html = render(head + sep + row);
    expect(html).toContain('data-n62-notice="limit"');
    expect(html).not.toMatch(/colspan="2"/);
    expect((html.match(/<td[ >]/g) || []).length).toBe(LIMIT_COLS);
  });

  it("counts the columns a cell above that spans down covers", () => {
    const head = "|" + Array.from({ length: LIMIT_COLS }, (_, i) => ` h${i} `).join("|") + "|\n";
    const sep = "|" + Array.from({ length: LIMIT_COLS }, () => "---").join("|") + "|\n";
    const first = "|" + Array.from({ length: LIMIT_COLS }, (_, i) => ` a${i} `).join("|") + "|\n";
    // the second row: ^^ under the first cell, so the 100th cell would be the 101st column
    const second = "| ^^ |" + Array.from({ length: LIMIT_COLS }, (_, i) => ` b${i} `).join("|") + "|\n";
    const html = render(head + sep + first + second);
    expect(html).toContain("data-n62-notice=\"limit\"");
    expect(html).not.toContain(">b99<");
  });

  it("a table within the limits has no notice, and the notice is written with the labels", () => {
    expect(render(big(LIMIT_ROWS, LIMIT_COLS))).not.toContain("n62-table-notice");
    const root = hydrated(big(LIMIT_ROWS + 1, 2), { locale: "cs-CZ", "table.noticeLimit": "Celkem {rows} × {cols}" });
    expect(root.querySelector(".n62-table-notice").textContent).toBe("Celkem 1\u00a0001 × 2");
  });
});
