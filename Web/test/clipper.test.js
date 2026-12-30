// The preprocessing script of the Share extension (docs/10, #1560). The pages are made up.

import { JSDOM } from "jsdom";
import { describe, expect, test } from "vitest";
import fs from "node:fs";
import { LIMITS, largest, readPage } from "../clipper/article.js";
import { OUT, script } from "../scripts/clipper.mjs";
import { tokenRegExp } from "../src/task-grammar.js";

const filler = "Tomatoes like a warm and sunny place, a deep bed and water in the morning. ".repeat(4);

function page(body, { title = "Growing tomatoes", url = "https://example.com/garden/tomatoes" } = {}) {
  const dom = new JSDOM(`<!doctype html><html><head><title>${title}</title></head><body>${body}</body></html>`, {
    url,
  });
  return readPage(dom.window.document, dom.window);
}

const article = (inner) => `<article><h2>Growing</h2><p>${filler}</p>${inner}<p>${filler}</p><p>${filler}</p></article>`;

const markdown = (inner) => page(article(inner)).markdown;

describe("what the page gives", () => {
  test("address, title, the article as Markdown and a plain preview", () => {
    const read = page(`<nav><a href="/">Home</a></nav>${article("<h3>Soil</h3><ul><li>compost</li></ul>")}`);
    expect(read.url).toBe("https://example.com/garden/tomatoes");
    expect(read.title).toBe("Growing tomatoes");
    expect(read.markdown).toContain("### Soil");
    expect(read.markdown).toMatch(/^-\s+compost$/m);
    expect(read.markdown).not.toContain("Home");
    expect(read.preview).toContain("Tomatoes like a warm");
    expect(read.preview).not.toContain("###");
  });

  test("a page without an article gives only the address and the title", () => {
    const read = page(`<div><a href="/a">One</a><a href="/b">Two</a></div>`);
    expect(read.markdown).toBeUndefined();
    expect(read.preview).toBeUndefined();
    expect(read.url).toBe("https://example.com/garden/tomatoes");
    expect(read.title).toBe("Growing tomatoes");
  });

  test("the selected text", () => {
    const dom = new JSDOM(`<p id="p">Water in the morning</p>`, { url: "https://example.com/" });
    const range = dom.window.document.createRange();
    range.selectNodeContents(dom.window.document.getElementById("p"));
    dom.window.getSelection().addRange(range);
    expect(readPage(dom.window.document, dom.window).selection).toBe("Water in the morning");
  });

  test("the page itself is not changed", () => {
    const dom = new JSDOM(article(`<script>1</script><div class="share">Share</div>`), { url: "https://example.com/" });
    const before = dom.window.document.documentElement.outerHTML;
    readPage(dom.window.document, dom.window);
    expect(dom.window.document.documentElement.outerHTML).toBe(before);
  });
});

describe("links and pictures", () => {
  test("relative addresses become absolute, brackets are encoded", () => {
    const text = markdown(`<p><a href="../soil_(clay)">clay</a> <img src="/i/red one.jpg" alt="A [red] one"></p>`);
    expect(text).toContain("[clay](https://example.com/soil_%28clay%29)");
    expect(text).toContain("![A \\[red\\] one](https://example.com/i/red%20one.jpg)");
  });

  test.each(["javascript:alert(1)", "data:text/html,x", "file:///etc/hosts", "note62://open?note=1"])(
    "a link to %s keeps only its text",
    (href) => {
      const text = markdown(`<p>See <a href="${href}">this page</a> now.</p>`);
      expect(text).toContain("See this page now.");
      expect(text).not.toContain("](");
    },
  );

  test.each(["data:image/png;base64,AAAA", "file:///tmp/a.png", "note62://vault/a.png"])(
    "a picture from %s is left out",
    (src) => expect(markdown(`<p><img src="${src}" alt="x"> text</p>`)).not.toContain("!["),
  );

  test("a picture without a usable src takes the biggest one of its set", () => {
    const text = markdown(
      `<p><img srcset="/s.jpg 1x, /l.jpg 2x" alt="A"> <img src="data:image/gif;base64,AA" srcset="/w1.jpg 400w, /w2.jpg 800w" alt="B">` +
        ` <img srcset="data:image/png;base64,AA 1x" alt="C"></p>`,
    );
    expect(text).toContain("![A](https://example.com/l.jpg)");
    expect(text).toContain("![B](https://example.com/w2.jpg)");
    expect(text).not.toContain("![C]");
  });

  test("a set of pictures is read however it is written, and fast", () => {
    const text = markdown(
      `<p><img srcset="/a,b.jpg 1x,/c.jpg 3x,  /d.jpg 2x" alt="A"> <img srcset="/only.jpg" alt="B">` +
        ` <img srcset="/x.jpg, /y.jpg 2x" alt="C"></p>`,
    );
    expect(text).toContain("![A](https://example.com/c.jpg)");
    expect(text).toContain("![B](https://example.com/only.jpg)");
    expect(text).toContain("![C](https://example.com/y.jpg)");
    const start = performance.now();
    expect(largest(",".repeat(200000), "https://example.com/")).toBeNull();
    expect(performance.now() - start).toBeLessThan(500);
  });

  test("a tracking pixel is left out", () => {
    expect(markdown(`<p><img src="/p.gif" width="1" height="1"> text</p>`)).not.toContain("![");
  });
});

describe("page text is only text", () => {
  test("no HTML, links, embeds, tags, tasks or math come out of it", () => {
    const text = markdown(
      `<p>&lt;img src="http://192.168.0.1/x"&gt; ![[Secret note]] [[Other]] #private $x$ %%hidden%% &amp;copy;</p>` +
        `<ul><li>[ ] pay</li></ul>`,
    );
    expect(text).not.toMatch(/(?<!\\)</);
    expect(text).not.toContain("[[");
    expect(text).not.toMatch(/(?<!\\)#private/);
    expect(text).not.toMatch(/(?<!\\)\$/);
    expect(text).not.toContain("%%");
    expect(text).not.toMatch(/(?<!\\)&copy;/);
    expect(text).not.toMatch(/^-\s+\[ \]/m);
  });

  test("nothing comes out of text split between elements", () => {
    const text = markdown(
      `<p>%<span>%hidden%</span>% =<span>=mark=</span>= &amp;<span>copy;</span> #<span>private</span></p>` +
        `<p>Look!<a href="/a">photo</a> and ^<a href="/b">note</a></p>`,
    );
    expect(text).not.toMatch(/%%|==|(?<!\\)&copy;|(?<!\\)#private|(?<!\\)[!^]\[/);
    expect(text).toContain("[photo](https://example.com/a)");
  });

  test("no tag comes out wherever Note62 would see one", () => {
    const tag = tokenRegExp("tag");
    const text = markdown(`<p>See (#private), "#second" [#third] *#fourth, \\#fifth and C#.</p>`);
    expect(text.match(tag)).toBeNull();
    expect(text).toContain("C#.");
  });

  test("an exclamation mark inside a text stays as it is", () => {
    expect(markdown("<p>Water! Not <b>too much</b>, 50% is fine.</p>")).toContain("Water! Not **too much**, 50% is");
  });

  test("forms, frames and scripts are left out", () => {
    const text = markdown(
      `<p>before</p><iframe src="https://example.com/f"></iframe><script>steal()</script>` +
        `<style>p{}</style><form><input value="x"><button>Buy</button></form>`,
    );
    expect(text).not.toMatch(/steal|<|Buy|p\{\}/);
  });

  test("a code block keeps a language of code, not one Note62 would run or draw", () => {
    const text = markdown(
      `<pre><code class="language-swift">let a = "#x"</code></pre>` +
        `<pre><code class="language-view">from: "/"</code></pre>` +
        `<pre><code class="language-mermaid">graph TD</code></pre>`,
    );
    expect(text).toContain('```swift\nlet a = "#x"\n```');
    expect(text).toContain('```\nfrom: "/"\n```');
    expect(text).not.toMatch(/```(view|mermaid)/);
  });

  test("a fence inside a code block does not end it", () => {
    const text = markdown("<pre>```\n![[Secret note]]\n```</pre>");
    expect(text).toContain("````\n```\n![[Secret note]]\n```\n````");
  });
});

describe("tables", () => {
  test("a table of data", () => {
    const text = markdown(
      `<table><thead><tr><th>Kind</th><th>Days</th></tr></thead>` +
        `<tbody><tr><td>Cherry | red</td><td></td></tr></tbody></table>`,
    );
    expect(text).toContain("| Kind | Days |\n| --- | --- |\n| Cherry \\| red |  |");
  });

  test("short rows are not filled up to the widest one", () => {
    const wide = `<tr>${"<td>a</td>".repeat(3000)}</tr>`;
    const text = markdown(`<table>${wide}${"<tr><td>b</td></tr>".repeat(3000)}</table>`);
    expect(text).toContain("| a | a |");
    expect(text.length).toBeLessThan(100000);
  });

  test("the caption stays above the table", () => {
    const row = "<tr><td>1</td><td>2</td></tr>";
    const text = markdown(`<table><caption>Harvest in <b>kilograms</b></caption>${row}${row}</table>`);
    expect(text).toContain("Harvest in **kilograms**\n\n| 1 | 2 |\n| --- | --- |\n| 1 | 2 |");
  });

  test("values under a spanning cell stay in their columns", () => {
    const text = markdown(
      `<table><tr><th rowspan="2">Country</th><th colspan="2">Cities</th></tr><tr><th>First</th><th>Second</th></tr>` +
        `<tr><td rowspan="2">France</td><td>Paris</td><td>1</td></tr><tr><td>Lyon</td><td>2</td></tr></table>`,
    );
    expect(text).toContain(
      "| Country | Cities |  |\n| --- | --- | --- |\n|  | First | Second |\n| France | Paris | 1 |\n|  | Lyon | 2 |",
    );
  });

  test("huge spans give the text of the table, not a huge table", () => {
    const row = `<tr><td colspan="1000" rowspan="1000">a</td><td>b</td></tr>`;
    const text = markdown(`<table>${row.repeat(300)}</table>`);
    expect(text).not.toContain("|");
    expect(text).toContain("a");
    expect(text.length).toBeLessThan(10000);
  });

  test("a table used for layout gives its content, no HTML", () => {
    const text = markdown(`<table><tr><td><p>only cell</p></td></tr></table>`);
    expect(text).toContain("only cell");
    expect(text).not.toMatch(/<|\|/);
  });
});

describe("limits of the extension's memory", () => {
  test("an article over the size limit is not taken", () => {
    const long = `<p>${"word ".repeat(1000)}</p>`.repeat(Math.ceil(LIMITS.markdownBytes / 5000) + 1);
    const read = page(article(long));
    expect(read.markdown).toBeUndefined();
    expect(read.url).toBe("https://example.com/garden/tomatoes");
  });

  test("a page with too many elements is not read", () => {
    const read = page(article("<i></i>".repeat(LIMITS.elements)));
    expect(read.markdown).toBeUndefined();
    expect(read.title).toBe("Growing tomatoes");
  });
});

describe("the built script", () => {
  test("is the one of the sources", async () => {
    expect(fs.readFileSync(OUT, "utf8")).toBe(await script());
  });

  test("gives Safari the record of the page", () => {
    const dom = new JSDOM(article(""), { url: "https://example.com/a", runScripts: "outside-only" });
    dom.window.TextEncoder = TextEncoder;
    dom.window.eval(fs.readFileSync(OUT, "utf8"));
    let read;
    dom.window.ExtensionPreprocessingJS.run({ completionFunction: (value) => (read = value) });
    expect(read.url).toBe("https://example.com/a");
    expect(read.markdown).toContain("## Growing");
  });
});
