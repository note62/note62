import { describe, expect, it } from "vitest";
import { render } from "./helpers.js";

const block = (body) => "```view\n" + body + "\n```\n";
const table = {
  kind: "table",
  notes: ["Projects/Kolo.md", "Projects/Auto.md"],
  columns: [{ label: "title", numeric: false }, { label: "price", numeric: true }],
  groups: [
    { count: 2, rows: [{ note: 0, title: "Kolo", cells: ["Kolo", "120"] }, { note: 1, title: "Auto", cells: ["Auto", "5"] }], totals: ["Celkem", "125"] },
  ],
  totals: ["Celkem", "125"],
  count: 2,
};

describe("view block", () => {
  it("is a placeholder without data and shows the first line of the definition", () => {
    const h = render(block("type: table\ncolumns: [title]"), { labels: { "view.placeholder": "Pohled" } });
    expect(h).toContain("view-placeholder");
    expect(h).toContain("Pohled: <code>type: table</code>");
    expect(h).not.toContain("view-open");
  });

  it("draws a table from the data found by the text of the block", () => {
    const h = render(block("type: table\n\n  columns: [title, price]  "), { viewBlocks: { "type: table\ncolumns: [title, price]": table } });
    expect(h).toContain('class="view-block view-table"');
    expect(h).toContain('<th>title</th><th class="num">price</th>');
    expect(h).toContain('<td class="num">120</td>');
    // the note of a row is an index into the notes of the data, not a path written in an attribute of the page
    expect(h).toContain('data-view-note="0"');
    expect(h).not.toContain("data-path");
    expect(h).toContain('<tfoot><tr class="view-totals"><td>Celkem</td><td class="num">125</td></tr></tfoot>');
    expect(h).toContain('<button type="button" class="view-open">');
  });

  it("keeps an empty value in the first column and links only the title column", () => {
    const data = {
      ...table,
      columns: [{ label: "price", numeric: true }, { label: "title", numeric: false }],
      groups: [{ count: 1, rows: [{ note: 0, title: "Alpha", cells: ["", "Alpha"] }] }],
      totals: null,
    };
    const h = render(block("type: table"), { viewBlocks: { "type: table": data } });
    expect(h).toContain('<td class="num"></td>');
    expect(h.match(/Alpha/g)).toHaveLength(1);
    expect(h).toContain('<td><a class="view-note" href=');
  });

  it("shows the title of a group with its count and says how many rows were left out", () => {
    const grouped = { ...table, hidden: 7, groups: [{ ...table.groups[0], title: "active", totals: null }] };
    const h = render(block("type: table"), { viewBlocks: { "type: table": grouped }, labels: { "view.more.other": "%d dalších" } });
    expect(h).toContain('<tr class="view-group"><th colspan="2">active<span class="view-count">2</span></th></tr>');
    expect(h).toContain("7 dalších");
  });

  it("writes the number of rows left out in the plural form of the language", () => {
    const more = (hidden, labels) =>
      render(block("type: table"), { viewBlocks: { "type: table": { ...table, hidden } }, labels }).match(/class="view-more">([^<]*)</)[1];
    const cs = {
      locale: "cs-CZ",
      "view.more.one": "%d další se nezobrazuje",
      "view.more.few": "%d další se nezobrazují",
      "view.more.many": "%d dalšího se nezobrazuje",
      "view.more.other": "%d dalších se nezobrazuje",
    };
    expect(more(1, cs)).toBe("1 další se nezobrazuje");
    expect(more(2, cs)).toBe("2 další se nezobrazují");
    expect(more(5, cs)).toBe("5 dalších se nezobrazuje");
    expect(more(21, cs)).toBe("21 dalších se nezobrazuje");
    const en = { locale: "en-US", "view.more.one": "%d more not shown", "view.more.other": "%d more not shown" };
    expect(more(1, en)).toBe("1 more not shown");
    expect(more(21, en)).toBe("21 more not shown");
    expect(more(3, { locale: "cs-CZ" })).toBe("3 more not shown");
    // The templates are Czech while the system locale of dates is Russian: the language of the templates decides.
    const mixed = { ...cs, locale: "ru-RU", pluralLocale: "cs" };
    expect(more(21, mixed)).toBe("21 dalších se nezobrazuje");
    expect(more(2, mixed)).toBe("2 další se nezobrazují");
  });

  it("shows an empty result and the error of a definition with its position", () => {
    expect(render(block("type: table"), { viewBlocks: { "type: table": { ...table, count: 0 } }, labels: { "view.empty": "Nic" } })).toContain('class="view-empty">Nic');
    const h = render(block("type: tabel"), { viewBlocks: { "type: tabel": { kind: "error", error: "1:7: neplatná hodnota" } }, labels: { "view.error": "Chyba" } });
    expect(h).toContain('<p class="view-error">Chyba: 1:7: neplatná hodnota</p>');
    expect(h).not.toContain("view-open");
  });

  it("draws a board with lanes, the limit, the state of a task and chips", () => {
    const data = {
      kind: "kanban",
      notes: ["A.md"],
      lanes: [
        { title: "Open", count: 2, limit: 1, over: true, cards: [{ note: 0, title: "Zavolat", due: "2026-12-11", priority: 2, state: "open", tags: ["kolo"] }] },
        { title: "No value", count: 0, over: false, cards: [] },
      ],
    };
    const h = render(block("type: kanban"), { viewBlocks: { "type: kanban": data }, labels: { "task.open": "Otevřený" } });
    expect(h).toContain('<section class="view-lane over"><h4>Open<span class="view-count">2 / 1</span></h4>');
    expect(h).toContain('class="view-card task-open"');
    expect(h).toContain('class="task-circle" data-state="open" aria-label="Otevřený"');
    expect(h).toContain("chip-priority p2");
    expect(h).toContain('<span class="chip chip-tag">#kolo</span>');
    expect(h).not.toContain('<button type="button" class="task-circle"');
  });

  it("gives the due chip of a card the date and the time for the page to word and to mark", () => {
    const card = (due) => ({ kind: "kanban", notes: ["A.md"], lanes: [{ title: "Open", count: 1, over: false, cards: [{ note: 0, title: "Zavolat", due, state: "open", tags: [] }] }] });
    const html = (due) => render(block("type: kanban"), { viewBlocks: { "type: kanban": card(due) } });
    expect(html("2026-12-11")).toContain('<span class="chip chip-date" data-date="2026-12-11">2026-12-11</span>');
    expect(html("2026-12-11T09:30:00")).toContain('data-date="2026-12-11" data-time="09:30"');
  });

  it("draws a calendar with a dot for a daily note, time, and later occurrences", () => {
    const data = {
      kind: "calendar",
      title: "prosinec 2026",
      notes: ["Daily/2026-12-10.md", "A.md"],
      weekdays: ["Po", "Út"],
      days: [
        { date: "2026-12-10", number: 10, today: true, outside: false, note: 0, entries: [{ note: 1, text: "Schůzka", time: "09:30", state: "open", priority: 1 }] },
        { date: "2026-12-11", number: 11, today: false, outside: true, entries: [{ note: 1, text: "Opakuj", state: "open", preview: true }] },
      ],
      undated: [{ note: 1, text: "Někdy", state: "progress" }],
    };
    const h = render(block("type: calendar"), { viewBlocks: { "type: calendar": data }, labels: { "view.undated": "Bez termínu", locale: "cs-CZ" } });
    expect(h).toContain("prosinec 2026");
    expect(h).toContain('class="view-day today"');
    expect(h).toContain('class="view-note view-daily" href="note62://vault/Daily/2026-12-10.md" data-view-note="0">10</a>');
    expect(h).toContain('<span class="view-time">9:30</span>');
    const american = render(block("type: calendar"), { viewBlocks: { "type: calendar": data }, labels: { locale: "en-US" } });
    expect(american.replace(/[\u202f\u00a0]/g, " ")).toContain('<span class="view-time">9:30 AM</span>');
    const clock24 = render(block("type: calendar"), { viewBlocks: { "type: calendar": data }, labels: { locale: "en-US", hourCycle: "h23" } });
    expect(clock24).toContain('<span class="view-time">09:30</span>');
    expect(h).toContain("view-entry task-open preview");
    expect(h).toContain("Bez termínu");
    expect(h).toContain("Někdy");
  });

  it("escapes what a note or a property contains (XSS)", () => {
    const evil = `<img src=x onerror=alert(1)>`;
    const data = { ...table, name: evil, notes: [`"><script>alert(1)</script>.md`], columns: [{ label: evil, numeric: false }], groups: [{ title: evil, count: 1, rows: [{ note: 0, title: evil, cells: [evil] }] }], totals: null };
    const h = render(block(`type: table\n${evil}`), { viewBlocks: { [`type: table\n${evil}`]: data } });
    expect(h).not.toContain("<img");
    expect(h).not.toContain("<script");
    expect(h).toContain("&lt;img src=x onerror=alert(1)&gt;");
    // the path of the note stays inside its attribute (percent-encoded)
    expect(h).not.toMatch(/href="[^"]*"[^>]*<script/);
  });

  it("ignores indexes and kinds the data does not hold, and does not read inherited keys", () => {
    const data = { ...table, groups: [{ count: 1, rows: [{ note: 9, title: "X", cells: ["X", "1"] }] }], totals: null };
    const h = render(block("type: table"), { viewBlocks: { "type: table": data } });
    expect(h).not.toContain("data-view-note");
    expect(render(block("constructor"), { viewBlocks: {} })).toContain("view-placeholder");
    expect(render(block("type: table"), { viewBlocks: { "type: table": { kind: "bogus" } } })).toContain("view-error");
  });

  it("a longer outer fence shows a view block as an example", () => {
    const h = render("````\n```view\ntype: table\n```\n````\n", { viewBlocks: { "type: table": table } });
    expect(h).not.toContain("view-block");
  });

  it("writes counts by the locale of the app", () => {
    const big = { ...table, hidden: 1234, groups: [{ ...table.groups[0], title: "active", count: 12345, totals: null }] };
    const lanes = { kind: "kanban", notes: [], lanes: [{ title: "Open", count: 1500, limit: 2000, over: false, cards: [] }] };
    const days = { kind: "calendar", title: "T", weekdays: [], days: [{ date: "2026-12-11", number: 11, entries: [] }], undated: [] };
    const run = (data, kind, locale) => render(block("type: " + kind), { viewBlocks: { ["type: " + kind]: data }, labels: { "view.more": "%d more", locale } });
    const english = run(big, "table", "en-US");
    expect(english).toContain('<span class="view-count">12,345</span>');
    expect(english).toContain("1,234 more");
    const czech = run(big, "table", "cs-CZ");
    expect(czech).toContain('<span class="view-count">12\u00a0345</span>');
    expect(czech).toContain("1\u00a0234 more");
    expect(run(lanes, "kanban", "en-US")).toContain('<span class="view-count">1,500 / 2,000</span>');
    expect(run(lanes, "kanban", "cs-CZ")).toContain('<span class="view-count">1\u00a0500 / 2\u00a0000</span>');
    expect(run(days, "calendar", "en-US")).toContain('<div class="view-daynum">11</div>');
    // a locale the page does not know falls back to the one of the page
    expect(run(big, "table", "xx-invalid-locale-")).toContain("view-count");
  });
});
