// Lazy chunk: PlantUML (TeaVM build, @plantuml/core) + its Graphviz layout engine (Viz.js).
// viz-global.js is a UMD; inside a bundle it attaches to `exports` instead of globalThis, so
// it is handed over explicitly (documented in the package README).
import * as Viz from "@plantuml/core/viz-global.js";

globalThis.PLANTUML_VIZ = Viz;

export { renderToString } from "@plantuml/core";
