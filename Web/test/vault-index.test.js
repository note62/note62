import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { buildIndex, envFor, resolveTarget } from "../scripts/vault-index.mjs";

function vault(files) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "n62-"));
  for (const [rel, text] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(root, rel)), { recursive: true });
    fs.writeFileSync(path.join(root, rel), text);
  }
  return root;
}

describe("reference resolver (mirrors the Swift prototype)", () => {
  it("ranks duplicate names by folder distance: same folder beats a subfolder", () => {
    const index = buildIndex(vault({ "A/Main.md": "", "A/Local.md": "", "A/Deep/Local.md": "" }));
    expect(resolveTarget(index, "A/Main.md", "Local")).toEqual({ path: "A/Local.md", ambiguous: false });
  });
  it("equal distance is ambiguous", () => {
    const index = buildIndex(vault({ "P/K/Servis.md": "", "P/K/Plan.md": "", "P/Z/Plan.md": "" , "P/Q/Plan.md": ""}));
    expect(resolveTarget(index, "P/Servis.md", "Plan").ambiguous).toBe(true);
  });
  it("revisits a note first reached beyond the depth limit when a shorter path reaches it", () => {
    const index = buildIndex(
      vault({
        "Main.md": "![[A]]\n\n![[D]]\n",
        "A.md": "![[B]]",
        "B.md": "![[C]]",
        "C.md": "![[D]]",
        "D.md": "[[Local]] ![[E]]",
        "Local.md": "",
        "E.md": "e",
      }),
    );
    const env = envFor(index, "Main.md", fs.readFileSync(path.join(index.root, "Main.md"), "utf8"));
    expect(env.noteLinks["D.md"]).toEqual({ Local: "Local.md", E: "E.md" });
    expect(env.notes["E.md"]).toBe("e");
  });
});
