// `!include` lines of a PlantUML diagram: Swift answers them (env.diagramIncludes), the page replaces the line.
import { describe, expect, it } from "vitest";
import { expandIncludes, includeKey } from "../src/plugins/blocks.js";
import { render } from "./helpers.js";

const fence = (body) => "```plantuml\n" + body + "\n```\n";
// the key of the answer for `line` in the block `src`
const K = (src, line) => includeKey(src, line);
const hashOf = (html) => /data-hash="([^"]+)"/.exec(html)?.[1];

describe("expandIncludes", () => {
  it("leaves a source without includes alone", () => {
    expect(expandIncludes("@startuml\nA -> B\n@enduml\n", undefined)).toEqual({ src: "@startuml\nA -> B\n@enduml\n" });
  });

  it("replaces the line by the text Swift found, keyed by the trimmed line", () => {
    const source = "@startuml\n  !include <C4/C4_Container>  \nP()\n@enduml";
    const includes = { [K(source, "!include <C4/C4_Container>")]: { text: "' c4\n!procedure P()\n!endprocedure" } };
    const out = expandIncludes(source, includes);
    expect(out.src).toBe("@startuml\n' c4\n!procedure P()\n!endprocedure\nP()\n@enduml");
  });

  it("knows all forms of the directive", () => {
    for (const d of ["!include", "!includeurl", "!include_once", "!include_many", "!includesub"]) {
      expect(expandIncludes(`${d} x.puml`, {})).toEqual({ pending: true });
    }
    expect(expandIncludes("!includes x.puml", {})).toEqual({ src: "!includes x.puml" });
    expect(expandIncludes("' !include x.puml", {})).toEqual({ src: "' !include x.puml" });
  });

  it("waits while Swift has not answered, and reports its error", () => {
    expect(expandIncludes("!include a.puml", undefined)).toEqual({ pending: true });
    expect(expandIncludes("!include a.puml", {})).toEqual({ pending: true });
    const key = K("!include a.puml", "!include a.puml");
    expect(expandIncludes("!include a.puml", { [key]: { error: "missing" } })).toEqual({ error: "missing" });
    expect(expandIncludes("!include a.puml", { [key]: {} })).toEqual({ pending: true });
  });

  it("does not trust inherited members of the table", () => {
    expect(expandIncludes("!include constructor", {})).toEqual({ pending: true });
  });
});

describe("plantuml fence with includes", () => {
  const src = "@startuml\n!include common.puml\nA -> B\n@enduml";

  it("hashes the expanded text, so a changed included file renders the diagram again", () => {
    const a = render(fence(src), { diagramIncludes: { "Note.md": { [K(src, "!include common.puml")]: { text: "skinparam x 1" } } } });
    const b = render(fence(src), { diagramIncludes: { "Note.md": { [K(src, "!include common.puml")]: { text: "skinparam x 2" } } } });
    expect(hashOf(a)).toBeTruthy();
    expect(hashOf(a)).not.toBe(hashOf(b));
    expect(a).toContain("skinparam x 1");
    expect(a).not.toContain("!include common.puml");
  });

  it("leaves the placeholder without a hash until Swift has answered", () => {
    const html = render(fence(src));
    expect(html).toContain('class="diagram"');
    expect(hashOf(html)).toBeUndefined();
  });

  it("shows the message of Swift in place of the diagram", () => {
    const html = render(fence(src), {
      labels: { diagramError: "Chyba v diagramu" },
      diagramIncludes: { "Note.md": { [K(src, "!include common.puml")]: { error: "Soubor chybí <x>" } } },
    });
    expect(html).toContain("diagram-error");
    expect(html).toContain("Chyba v diagramu");
    expect(html).toContain("Soubor chybí &lt;x&gt;");
    expect(hashOf(html)).toBeUndefined();
  });

  it("takes the answer of the file the diagram comes from", () => {
    const answers = {
      "A/one.puml.n62diagram.md": { [K("!include style.puml", "!include style.puml")]: { text: "skinparam a 1" } },
      "B/two.puml.n62diagram.md": { [K("!include style.puml", "!include style.puml")]: { error: "missing in B" } },
    };
    const html = render(fence("!include style.puml"), { notePath: "A/one.puml.n62diagram.md", diagramIncludes: answers });
    expect(html).toContain("skinparam a 1");
    const other = render(fence("!include style.puml"), { notePath: "B/two.puml.n62diagram.md", diagramIncludes: answers });
    expect(other).toContain("missing in B");
    expect(hashOf(render(fence("!include style.puml"), { notePath: "C/x.md", diagramIncludes: answers }))).toBeUndefined();
  });

  it("does not touch mermaid blocks or diagrams without includes", () => {
    const plain = "@startuml\nA -> B\n@enduml";
    expect(hashOf(render(fence(plain)))).toBeTruthy();
    expect(hashOf(render("```mermaid\nflowchart LR\n  A --> B\n```\n"))).toBeTruthy();
  });

  it("keeps the answers of two blocks with the same include line apart", () => {
    // the line is a comment in one block (kept as it is) and a real include in the other (it fails)
    const commented = "/'\n!include missing.puml\n'/";
    const real = "!include missing.puml";
    const answers = {
      "Note.md": {
        [K(commented, "!include missing.puml")]: { text: "!include missing.puml" },
        [K(real, "!include missing.puml")]: { error: "Soubor chybí" },
      },
    };
    const note = fence(commented) + "\n" + fence(real);
    for (const text of [note, fence(real) + "\n" + fence(commented)]) {
      const html = render(text, { diagramIncludes: answers });
      expect(html.match(/diagram-error/g)).toHaveLength(1);
      // the commented block is drawn (has a hash), only the real one is the error
      expect(html.match(/data-hash=/g)).toHaveLength(1);
    }
  });

  it("finds the answer of a block that is indented or ends with empty lines", () => {
    const answers = { "Note.md": { [K("!include a.puml", "!include a.puml")]: { text: "A" } } };
    const html = render("- ```plantuml\n  !include a.puml\n\n  ```\n", { diagramIncludes: answers });
    expect(hashOf(html)).toBeTruthy();
  });
});
