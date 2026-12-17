// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { LineIndex } from "../src/lineindex.js";

// jsdom has no layout: a block counts as rendered unless it sits inside a closed <details>
Element.prototype.getClientRects = function () {
  const d = this.parentElement && this.parentElement.closest("details:not([open])");
  return d && !(this.tagName === "SUMMARY" && this.parentElement === d) ? [] : [{}];
};

function build(html) {
  const root = document.createElement("div");
  root.innerHTML = html;
  document.body.append(root);
  return new LineIndex(root);
}

describe("LineIndex", () => {
  const html =
    '<p data-line="0" data-line-end="1">a</p>' +
    '<details class="callout" data-line="2" data-line-end="8"><summary>T</summary><div><p data-line="4" data-line-end="6">inner</p></div></details>' +
    '<p data-line="9" data-line-end="10">b</p>';

  it("finds a line in a table whose rows were reordered by sorting", () => {
    const idx = build(
      '<table data-line="3" data-line-end="7"><tbody data-line="5" data-line-end="7"><tr data-line="6" data-line-end="7"><td data-line="6" data-line-end="7">b</td></tr>' +
        '<tr data-line="5" data-line-end="6"><td data-line="5" data-line-end="6">a</td></tr></tbody></table>',
    );
    expect(idx.find(5).el.textContent).toBe("a");
    expect(idx.find(6).el.textContent).toBe("b");
  });

  it("maps a line inside a folded callout to the callout itself", () => {
    const idx = build(html);
    expect(idx.find(4).el.tagName).toBe("DETAILS");
    expect(idx.find(5).el.tagName).toBe("DETAILS");
    expect(idx.find(9).el.textContent).toBe("b");
  });

  it("an unfolded callout exposes its inner block (after invalidate)", () => {
    const idx = build(html);
    idx.find(4);
    idx.root.querySelector("details").open = true;
    idx.invalidate();
    expect(idx.find(4).el.textContent).toBe("inner");
  });
});

describe("LineIndex at the top of a note with frontmatter", () => {
  // the note starts with 7 frontmatter lines (0-6) that the preview does not show: the first block is line 8
  const html = '<h1 data-line="8" data-line-end="9">T</h1><p data-line="10" data-line-end="11">a</p>';
  const setScroll = (y) => Object.defineProperty(window, "scrollY", { value: y, configurable: true });
  const place = (idx, tops) => {
    // jsdom has no layout: give the blocks a position (document coordinates) relative to the scroll offset
    idx.root.querySelectorAll("[data-line]").forEach((el, i) => {
      el.getBoundingClientRect = () => ({
        top: tops[i] - window.scrollY,
        bottom: tops[i] + 30 - window.scrollY,
        height: 30,
      });
    });
  };
  let target = null;
  window.scrollTo = (x, y) => {
    target = y;
  };

  it("maps the frontmatter lines to the top of the page", () => {
    const idx = build(html);
    setScroll(0);
    place(idx, [28, 90]);
    idx.scrollToLine(0);
    expect(target).toBe(0);
    idx.scrollToLine(6.5);
    expect(target).toBe(0);
  });

  it("maps the first line after the frontmatter to the first block", () => {
    const idx = build(html);
    setScroll(0);
    place(idx, [28, 90]);
    idx.scrollToLine(8);
    expect(target).toBe(28);
  });

  it("reports line 0 at scrollTop 0 and the first block line once scrolled", () => {
    const idx = build(html);
    setScroll(0);
    place(idx, [28, 90]);
    expect(idx.lineAtTop()).toBe(0);
    setScroll(28);
    expect(idx.lineAtTop()).toBe(8);
  });

  it("a note without frontmatter keeps line 0 at the top", () => {
    const idx = build('<h1 data-line="0" data-line-end="1">T</h1>');
    setScroll(0);
    place(idx, [28]);
    expect(idx.lineAtTop()).toBe(0);
    idx.scrollToLine(0);
    expect(target).toBe(28);
  });
});
