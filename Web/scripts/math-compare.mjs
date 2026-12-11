// Porovnání dvou KaTeX pluginů nad stejným vstupem (podklad pro ADR 0002).
import MD from "markdown-it";
import vscodeKatex from "@vscode/markdown-it-katex";
import texmath from "markdown-it-texmath";
import katex from "katex";

const src = [
  "Inline: $x^2 + y^2 = z^2$ a $\\frac{a}{b}$. Cena je 5 $ a 7 $ (dolary s mezerami).",
  "",
  "$$",
  "\\int_0^1 x^2\\,dx = \\frac{1}{3}",
  "$$",
  "",
  "$$ E = mc^2 $$",
  "",
  "Neplatný: $\\frac{1}{$ a $5 a $6 text",
  "",
].join("\n");

const strip = (s) => s.replace(/<span class="katex-html".*?<\/span><\/span><\/span>/gs, "[html]").replace(/<math.*?<\/math>/gs, "[mathml]");
const a = new MD().use(vscodeKatex.default ?? vscodeKatex, { throwOnError: false });
const b = new MD().use(texmath.default ?? texmath, { engine: katex, delimiters: "dollars", katexOptions: { throwOnError: false } });
console.log("--- @vscode/markdown-it-katex\n" + strip(a.render(src)));
console.log("--- markdown-it-texmath\n" + strip(b.render(src)));
