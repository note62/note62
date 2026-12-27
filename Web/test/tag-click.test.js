// @vitest-environment jsdom
import DOMPurify from "dompurify";
import { describe, expect, it } from "vitest";
import { tagAt } from "../src/tag-click.js";
import { sanitize } from "../src/sanitize.js";
import { render } from "./helpers.js";

function page(text) {
  const d = document.implementation.createHTMLDocument("t");
  d.body.innerHTML = render(text, { links: { "Note": "Note.md" } });
  return d;
}

describe("a tag of the text", () => {
  it("is announced as a link that can be reached by the keyboard", () => {
    const tag = page("work on #Area/Sub now").querySelector("span.tag");
    expect(tag.getAttribute("role")).toBe("link");
    expect(tag.getAttribute("tabindex")).toBe("0");
  });

  it("keeps these attributes through the sanitiser", () => {
    const d = document.implementation.createHTMLDocument("t");
    d.body.innerHTML = sanitize(DOMPurify, render("#kolo"));
    const tag = d.querySelector("span.tag");
    expect([tag.getAttribute("role"), tag.getAttribute("tabindex")]).toEqual(["link", "0"]);
  });

  it("gives its name as written, without the mark", () => {
    const d = page("work on #Area/Sub now");
    expect(tagAt(d.querySelector("span.tag"))).toBe("Area/Sub");
  });

  it("is found from an element inside it", () => {
    const d = document.implementation.createHTMLDocument("t");
    d.body.innerHTML = '<span class="tag">#<mark>kolo</mark></span>';
    expect(tagAt(d.querySelector("mark"))).toBe("kolo");
  });

  it("is nothing for other text", () => {
    const d = page("plain `#code` and # not");
    expect(tagAt(d.body.querySelector("p"))).toBeNull();
    expect(d.querySelector("span.tag")).toBeNull();
  });

  it("leaves the click to a link around it", () => {
    const d = page("[see #kolo](https://example.com)");
    const tag = d.querySelector("span.tag");
    expect(tag).not.toBeNull();
    expect(tagAt(tag)).toBeNull();
  });
});
