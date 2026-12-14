// The PlantUML blocks of a note, as markdown-it (the renderer of the preview) finds them. The same table is read by
// MarkdownKitTests (`PlantUMLBlocksTests`): the host answers the `!include` lines of exactly the blocks the page draws.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { parseBody, prepare } from "../src/render.js";

const table = JSON.parse(
  fs.readFileSync(path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../Fixtures/Conformance/plantuml-blocks.json"), "utf8"),
);

/** The content of every plantuml fence, nested ones too, without the newline that ends the last line. */
export function plantumlBlocks(markdown) {
  const tokens = parseBody(prepare(markdown).body, { labels: {}, notePath: "N.md" });
  return tokens
    .filter((t) => t.type === "fence" && (t.info.trim().split(/\s+/)[0] || "").toLowerCase() === "plantuml")
    .map((t) => t.content.replace(/\n$/, ""));
}

describe("plantuml-blocks.json", () => {
  for (const { name, markdown, blocks } of table) {
    it(name, () => {
      expect(plantumlBlocks(markdown)).toEqual(blocks);
    });
  }
});
