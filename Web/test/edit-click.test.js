// @vitest-environment jsdom
import { afterEach, describe, expect, it } from "vitest";
import { close, initDiagramZoom, isOpen, refresh } from "../src/diagram-zoom.js";
import { installEditClick } from "../src/edit-click.js";

let uninstall = () => {};
afterEach(() => uninstall());

const LABELS = { close: "Close" };

function page() {
  document.body.innerHTML =
    '<main id="content"><div class="diagram" data-line="3" data-line-end="6"><div class="diagram-body">' +
    '<svg width="1000" height="500"><rect/></svg></div></div>' +
    '<p data-line="8" data-line-end="9"><a class="wikilink" href="x">link</a></p></main>';
  const content = document.getElementById("content");
  content.querySelector("svg").getBoundingClientRect = () => ({ width: 500 });
  initDiagramZoom(content, () => LABELS);
  refresh(content, LABELS);
  const posted = [];
  uninstall = installEditClick(document, { post: (m) => posted.push(m) });
  return { content, posted, rect: content.querySelector("rect"), link: content.querySelector("a") };
}

const click = (el, init = {}) => {
  const event = new MouseEvent("click", { bubbles: true, cancelable: true, ...init });
  el.dispatchEvent(event);
  return event;
};

describe("⌥-click", () => {
  it("goes to the editor and does not open the zoom of a diagram", () => {
    const { posted, rect } = page();
    const event = click(rect, { altKey: true });
    expect(isOpen()).toBe(false);
    expect(event.defaultPrevented).toBe(true);
    expect(posted).toEqual([{ type: "editAt", line: 3, word: null, occurrence: 0, offset: 0 }]);
    // a plain click still zooms
    click(rect);
    expect(isOpen()).toBe(true);
    close();
  });

  it("is not seen by any other listener of the page, so it does not act on a link either", () => {
    const { content, posted, link } = page();
    let seen = 0;
    content.addEventListener("click", () => seen++);
    document.addEventListener("click", () => seen++);
    click(link, { altKey: true });
    expect(seen).toBe(0);
    expect(posted).toHaveLength(1);
    expect(posted[0].line).toBe(8);
  });

  it("is only the ⌥ gesture: with another modifier it is an ordinary click", () => {
    const { posted, rect } = page();
    for (const init of [{ altKey: true, shiftKey: true }, { altKey: true, metaKey: true }, { altKey: true, ctrlKey: true }]) {
      click(rect, init);
    }
    expect(posted).toEqual([]);
    close();
  });

  it("makes the zoom ignore the gesture even when the page does not take it first", () => {
    document.body.innerHTML =
      '<main id="content"><div class="diagram"><div class="diagram-body"><svg width="1000" height="500"><rect/></svg></div></div></main>';
    const content = document.getElementById("content");
    content.querySelector("svg").getBoundingClientRect = () => ({ width: 500 });
    initDiagramZoom(content, () => LABELS);
    refresh(content, LABELS);
    click(content.querySelector("rect"), { altKey: true });
    expect(isOpen()).toBe(false);
  });
});
