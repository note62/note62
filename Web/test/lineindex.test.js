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
