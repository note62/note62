// Pictures and advertising blocks of a shared article (docs/10, #1586). The pages are made up.

import { JSDOM } from "jsdom";
import { afterEach, describe, expect, test, vi } from "vitest";
import { readPage } from "../clipper/article.js";
import { addMainPicture, largest, removeAds, samePicture } from "../clipper/pictures.js";

const filler = "Tomatoes like a warm and sunny place, a deep bed and water in the morning. ".repeat(4);
const text = `<p>${filler}</p><p>Second. ${filler}</p><p>Third. ${filler}</p>`;
const headline = "<h1>Growing tomatoes</h1>";

/** The Markdown of a page; `live` may change the page first, as its scripts and its layout would. */
function markdown(body, { head = "", live = () => {} } = {}) {
  const dom = new JSDOM(`<!doctype html><html><head><title>Growing tomatoes</title>${head}</head><body>${body}</body></html>`, {
    url: "https://news.example/garden/tomatoes",
  });
  live(dom.window.document);
  return readPage(dom.window.document, dom.window).markdown;
}

const pictures = (read) => [...read.matchAll(/!\[[^\]]*\]\(([^)]*)\)/g)].map((match) => match[1]);
const declared = (address) => ({ head: `<meta property="og:image" content="${address}">` });
const drawn = (selector, width) => (document) =>
  Object.defineProperty(document.querySelector(selector), "clientWidth", { value: width });

const sized = (name, width) => `//cdn.example/x/${name}.jpeg?fl=cro,0,213,4096,2304%7Cres,${width},,1%7Cwebp,75`;
const set = (name) => [320, 700, 1400].map((width) => `${sized(name, width)} ${width}w`).join(", ");
const adIcon = `<a href="https://ads.example/ad-info#id=1"><img src="https://ads.example/x.svg" alt="Shop"></a>`;

/** The structure of a news page: the main picture is in a block of its own before the element with the text. */
const news = (attributes) => `
  <header><a href="/"><img src="/logo.png" alt="News" width="400"></a></header>
  <div class="a1"><div>${headline}</div></div>
  <div class="a2 author-header"><a href="/author/jane"><img src="/jane.jpg" alt="Jane"></a></div>
  <div class="a3"><div data-e2e="main-media"><figure><div role="button"><img alt="A bed" height="2304" width="4096"
    sizes="100vw" ${attributes}></div><figcaption><p>Tomatoes in June.</p></figcaption></figure></div></div>
  <div class="a4"><p>A short introduction.</p></div>
  <div class="a5"><article><div class="rich"><p>${filler}</p>
    <div class="js-ad x-advert--mobile"><p>Reklama</p><div class="slot">${adIcon}</div></div><p>Second. ${filler}</p>
    <div class="b7">${adIcon}</div><p>Third. ${filler}</p></div></article></div>
  <div class="related"><a href="/other"><figure><img src="/other.jpg" alt="Other" width="600"></figure>Other</a></div>`;

describe("the main picture", () => {
  test("outside the element with the text it comes first, with its caption, and no advertising with it", () => {
    const read = markdown(news(`srcSet="${set("bed")}"`));
    expect(read.startsWith(`![A bed](https:${sized("bed", 1400)})\n\nTomatoes in June.\n\nA short introduction.\n\nTomatoes`)).toBe(true);
    expect(pictures(read)).toHaveLength(1);
    expect(read).not.toMatch(/Reklama|ads\.example/);
    expect(read).toContain("Second.");
    expect(read).toContain("Third.");
  });

  test.each([
    ["lazy attributes", `src="data:image/gif;base64,R0lGOD" data-srcset="${set("bed")}"`],
    ["a lazy address over a placeholder", `class="lazy" src="/blank.gif" data-src="${sized("bed", 1400)}"`],
    ["a lazy address of a service", `src="/blank.gif" data-src="https://cdn.example/image?file=bed.jpg"`, "https://cdn.example/image?file=bed.jpg"],
    ["a lazy address without a file", `class="lazyload" src="/blank.gif" data-src="https://cdn.example/7"`, "https://cdn.example/7"],
    ["another attribute", `class="lazyload" src="/blank.gif" data-id="7" data-url="/real.jpg?a=1"`, "https://news.example/real.jpg?a=1"],
    ["a set in another attribute", `src="data:image/gif;base64,R0" data-sizes-of="/s.jpg 300w, /l.jpg 900w"`, "https://news.example/l.jpg"],
    ["a small src beside a set", `src="${sized("bed", 320)}" srcset="${set("bed")}"`],
  ])("is found from %s", (_, attributes, address = `https:${sized("bed", 1400)}`) => {
    expect(pictures(markdown(news(attributes)))).toEqual([address]);
  });

  test("is found in a picture whose sources alone have an address", () => {
    const picture = `<picture><source srcset="/bed-700.webp 700w, /bed-1400.webp 1400w"><img alt="A bed"></picture>`;
    expect(pictures(markdown(`${headline}<div>${picture}</div><div><article>${text}</article></div>`))).toEqual([
      "https://news.example/bed-1400.webp",
    ]);
    expect(pictures(markdown(`<article>${headline}<p>${filler}</p>${picture}${text}</article>`))).toEqual([
      "https://news.example/bed-1400.webp",
    ]);
  });

  test("is there once when the text has it too, in another size", () => {
    const top = `${headline}<div><figure><img src="/i/bed-1200x800.jpg" alt="Top"></figure></div>`;
    const read = markdown(
      `${top}<div><article>${text}<figure><img src="/i/bed-300x200.jpg?resize=300"><figcaption>June</figcaption></figure><p><img src="/i/soil.jpg"></p>${text}</article></div>`,
    );
    expect(pictures(read)).toEqual(["https://news.example/i/bed-1200x800.jpg", "https://news.example/i/soil.jpg"]);
    expect(read.split("June")).toHaveLength(2);
  });

  test.each([
    ["a table", "<table><tr><th>A</th><th>B</th></tr><tr><td>kept</td><td>2</td></tr></table>"],
    ["code", "<pre>kept()</pre>"],
    ["paragraphs", "<p>Text kept.</p>"],
    ["another caption", "<figcaption>Text kept.</figcaption>"],
    ["another picture", `<img src="/kept.jpg">`],
  ])("found in the text again takes nothing with it: %s", (_, inner) => {
    const top = `${headline}<div><figure><img src="/i/bed.jpg"><figcaption>June</figcaption></figure></div>`;
    const read = markdown(`${top}<div><article>${text}<figure><img src="/i/bed.jpg">${inner}</figure>${text}</article></div>`);
    expect(read).toContain("kept");
    expect(read.split("/i/bed.jpg")).toHaveLength(2);
  });

  test("stays where the reader has it at the start", () => {
    const read = markdown(`<article>${headline}<figure><img src="/bed.jpg"><figcaption>June</figcaption></figure>${text}</article>`);
    expect(pictures(read)).toEqual(["https://news.example/bed.jpg"]);
    expect(read.split("June")).toHaveLength(2);
  });

  test("above the headline is taken when the page names it as its picture", () => {
    const body = `<div class="hero"><img src="/i/bed.jpg?w=900"></div>${headline}<div><article>${text}</article></div>`;
    expect(pictures(markdown(body, declared("https://news.example/i/bed.jpg?w=1200")))).toHaveLength(1);
    expect(pictures(markdown(body))).toEqual([]);
  });

  test("named by the page and inside the text stays in its place", () => {
    const body = `<article>${headline}${text}<p><img src="/i/bed.jpg"></p>${text}</article>`;
    const read = markdown(body, declared("/i/bed.jpg"));
    expect(pictures(read)).toHaveLength(1);
    expect(read.startsWith("![")).toBe(false);
  });

  test.each([
    ["a logo", `<a href="/"><img src="/logo.png" width="500"></a>`],
    ["a drawn logo", `<figure><img src="/logo.svg"></figure>`],
    ["an avatar", `<div class="author"><figure><img src="/jane.jpg"></figure></div>`],
    ["a small picture", `<figure><img src="/jane.jpg" width="48" height="48"></figure>`],
    ["a wide tracking picture", `<figure><img src="/t.jpg" width="800" height="1"></figure>`],
    ["a flat banner", `<figure><img src="/t.jpg" width="728" height="90"></figure>`],
    ["a picture of unknown size on its own", `<div><img src="/jane.jpg"></div>`],
    ["a recommended article", `<a href="/other"><figure><img src="/other.jpg" width="800"></figure></a>`],
    ["an advertisement", `<div class="adslot"><figure><img src="/shovel.jpg" width="800"></figure></div>`],
    ["a hidden picture", `<figure hidden><img src="/a.jpg" width="800"></figure>`],
    ["a picture hidden by its style", `<div style="display: none"><img src="/a.jpg" width="800"></div>`],
    ["a picture of a side column", `<aside><figure><img src="/other.jpg" width="800"></figure></aside>`],
  ])("is not %s", (_, inner) => {
    expect(pictures(markdown(`${headline}<div>${inner}</div><div><article>${text}</article></div>`))).toEqual([]);
  });

  test("the size it is drawn in decides", () => {
    const body = `${headline}<div><img id="top" src="/top.jpg"></div><div><article>${text}</article></div>`;
    expect(pictures(markdown(body, { live: drawn("#top", 700) }))).toHaveLength(1);
    expect(pictures(markdown(body.replace(/<img[^>]*>/, "<figure>$&</figure>"), { live: drawn("#top", 40) }))).toEqual([]);
  });
});

describe("advertising blocks", () => {
  const inside = (inner, options) => markdown(`<article>${headline}<p>${filler}</p>${inner}${text}</article>`, options);

  test("a block named as advertising is left out, a wrapper of the article is not", () => {
    expect(inside(`<div id="ad-slot-3"><p>Buy a shovel</p><img src="/shovel.jpg"></div>`)).not.toMatch(/shovel/);
    expect(inside(`<div class="has-ads"><p>Water them.</p></div>`)).toContain("Water them.");
    expect(inside(`<div class="ads"><p>${filler}${filler}</p></div>`).split(filler.trim()).length).toBeGreaterThan(5);
    expect(inside(`<div class="download shadow"><p>Read more.</p></div>`)).toContain("Read more.");
  });

  test.each([
    ["a heading named by its text", `<h2 id="advertising-rules">Rules kept</h2>`],
    ["a short section", `<section id="ads"><h2>Rules</h2><p>Text kept.</p></section>`],
    ["a paragraph", `<p class="ad">Text kept.</p>`],
    ["a word in a sentence", `<p>The <span class="ad">text kept</span> is here.</p>`],
    ["a list", `<div class="ads"><ul><li>Text kept</li></ul></div>`],
    ["a table", `<div class="ads"><table><tr><th>A</th><th>B</th></tr><tr><td>kept</td><td>2</td></tr></table></div>`],
    ["code", `<div class="ads"><pre>kept()</pre></div>`],
    ["a quote", `<div class="ads"><blockquote>Text kept.</blockquote></div>`],
    ["a picture with a caption", `<div class="ads"><figure><img src="/a.jpg"><figcaption>Text kept.</figcaption></figure></div>`],
    ["a sentence or two", `<div class="ad"><p>${filler.slice(0, 150)} kept.</p></div>`],
    ["an advertorial", `<div class="advertorial"><p>Text kept.</p></div>`],
    ["the text of a link to a page about advertising", `<p><a href="/ads"><img src="/i.svg"> Text kept</a></p>`],
  ])("%s of the article is never left out", (_, inner) => expect(inside(inner)).toContain("kept"));

  test("pictures and links of the article stay", () => {
    const read = inside(
      `<p><a href="https://ci.example/build"><img src="https://ci.example/badge.svg" alt="Build"></a></p>` +
        `<p><a href="https://law.example/advertising/rules">the rules of advertising</a></p>` +
        `<p><a href="https://law.example/advertising/chart"><img id="chart" src="/chart.svg" alt="Chart"></a></p>`,
      { live: drawn("#chart", 600) },
    );
    expect(read).toContain("[![Build](https://ci.example/badge.svg)](https://ci.example/build)");
    expect(read).toContain("[the rules of advertising](https://law.example/advertising/rules)");
    expect(read).toContain("![Chart]");
  });
});

describe("addresses", () => {
  afterEach(() => vi.unstubAllGlobals());

  test("a source in a format the browser would pass over is not taken", () => {
    const source = `<source type="image/jxl" srcset="/a.jxl">`;
    const read = (inner) => pictures(markdown(`<article>${headline}<p>${filler}</p><picture>${inner}</picture>${text}</article>`));
    expect(read(`${source}<img src="/plain.jpg">`)).toEqual(["https://news.example/plain.jpg"]);
    expect(read(`${source}<img src="/blank.gif">`)).toEqual(["https://news.example/blank.gif"]);
    expect(read(`<source type="image/webp" srcset="/a.webp"><img src="/plain.jpg">`)).toEqual(["https://news.example/a.webp"]);
  });

  test("a source for another medium is not taken before what the page shows", () => {
    vi.stubGlobal("matchMedia", (media) => ({ matches: media === "screen" }));
    const read = (inner) => pictures(markdown(`<article>${headline}<p>${filler}</p><picture>${inner}</picture>${text}</article>`));
    const [print, screen] = ["print", "screen"].map((media) => `<source media="${media}" srcset="/${media}.jpg 1x">`);
    expect(read(`${print}<img src="/plain.jpg">`)).toEqual(["https://news.example/plain.jpg"]);
    expect(read(`${print}${screen}<img src="/plain.jpg">`)).toEqual(["https://news.example/screen.jpg"]);
    expect(read(`${print}<img src="/blank.gif">`)).toEqual(["https://news.example/print.jpg"]);
  });

  const places = ["srcset", "src", "data-src", "data-srcset", "source srcset", "source data-srcset"];
  const placeholders = {
    nothing: null,
    empty: "",
    "a data address": "data:image/gif;base64,R0lGODlhAQABAAAAACw=",
    "one pixel": "/i/1x1.gif",
    "a blank picture": "/blank.gif",
    "a blurred picture": "/i/bed-blur.jpg",
    "a tiny size": "/i/bed.jpg?w=20",
  };

  /** A picture with `real` in the places `where` and `placeholder` in all the others. */
  function image(where, placeholder, names) {
    const attribute = (place) => {
      const value = where.includes(place) ? "/i/bed.jpg" : placeholder;
      if (value === null) return "";
      return ` ${place.replace("source ", "")}="${value}${value && place.endsWith("srcset") ? " 1x" : ""}"`;
    };
    const [own, source] = [places.slice(0, 4), places.slice(4)].map((some) => some.map(attribute).join(""));
    return `<picture><source${source}><img class="${names}" alt="Bed"${own}></picture>`;
  }

  // Every place and every two places of the real picture, with every placeholder in all the others.
  const cases = places.flatMap((one, index) => places.slice(index).map((two) => [...new Set([one, two])]));
  test.each(cases.map((where) => [where.join(" and "), where]))("the picture in %s wins over any placeholder", (_, where) => {
    for (const [name, placeholder] of Object.entries(placeholders)) {
      for (const names of ["", "lazyload"]) {
        const inner = image(where, placeholder, names);
        expect(pictures(markdown(`<article>${headline}<p>${filler}</p>${inner}${text}</article>`)), `${name}: ${inner}`).toEqual([
          "https://news.example/i/bed.jpg",
        ]);
      }
    }
  });

  test("a set gives the biggest picture that is not bigger than a note needs", () => {
    expect(largest("/a.jpg 320w, /b.jpg 1600w, /c.jpg 4096w", "https://e.example/")).toBe("https://e.example/b.jpg");
    expect(largest("/c.jpg 4096w, /b.jpg 3000w", "https://e.example/")).toBe("https://e.example/b.jpg");
  });

  test.each([
    ["https://e.example/a.jpg?w=1", "https://e.example/a.jpg?w=2", true],
    ["https://e.example/a.jpg?fl=res,1%7Cwebp", "https://e.example/a.jpg?fl=res,2", true],
    ["https://e.example/a.jpg?id=1", "https://e.example/a.jpg?id=2", false],
    ["https://e.example/w800/a.jpg", "https://e.example/w1200/a.jpg", true],
    ["https://e.example/image?url=a&w=1", "https://e.example/image?url=a&w=2", true],
    ["https://e.example/image?url=a&w=1", "https://e.example/image?url=b&w=1", false],
    ["https://e.example/image?s=1", "https://e.example/image?s=2", false],
    ["https://e.example/image?of=1,2", "https://e.example/image?of=1,3", false],
    ["https://e.example/2025/a.jpg", "https://e.example/2026/a.jpg", false],
  ])("%s and %s", (one, other, same) => expect(samePicture(one, other)).toBe(same));

  test("deep advertising blocks full of pictures do not take long", () => {
    const deep = "<div class='ad'>".repeat(500) + "<img src='/a.jpg'>".repeat(3000) + "</div>".repeat(500);
    const { document } = new JSDOM(`${headline}<div>${deep}</div><article>${text}</article>`, { url: "https://e.example/" }).window;
    const copy = document.cloneNode(true);
    const start = performance.now();
    removeAds(document, copy);
    addMainPicture(document, copy.querySelector("article"), "Growing tomatoes");
    expect(performance.now() - start).toBeLessThan(3000);
  });
});
