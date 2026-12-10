import { describe, expect, it } from "vitest";
import { render } from "./helpers.js";

describe("transcluded sections use the anchor slug", () => {
  const note =
    "# T\n\n## Stav [hotovo]{.badge .green}\n\nTělo stavu.\n\n### Podsekce\n\nhloubka\n\n## Další *tučně* `kód`\n\ndalší odstavec\n\n```\n## Stav hotovo\n```\n";
  const env = { links: { N: "n.md" }, notes: { "n.md": note } };

  it("a heading with a badge is found by the text used for its anchor", () => {
    const h = render("![[N#Stav hotovo]]", env);
    expect(h).toContain("Tělo stavu.");
    expect(h).toContain("hloubka"); // deeper headings belong to the section
    expect(h).not.toContain("dalsi");
    expect(h).not.toContain("Další");
  });

  it("formatted headings, case differences", () => {
    expect(render("![[N#další tučně kód]]", env)).toContain("<p>další odstavec</p>");
  });

  it("a heading inside a code fence is not a section", () => {
    const h = render("![[N#Stav hotovo]]", { links: { N: "n.md" }, notes: { "n.md": "```\n## Stav hotovo\ntext\n```\n" } });
    expect(h).toContain("wikilink unresolved embed");
  });

  it("block id: found through the parsed paragraph, ids in code are ignored", () => {
    const e = { links: { N: "n.md" }, notes: { "n.md": "```\nx ^blk\n```\n\nOdstavec ^blk\n" } };
    const h = render("![[N#^blk]]", e);
    expect(h).toContain("Odstavec");
    expect(h).not.toContain("<pre");
  });
});
