# ADR 0010: Graphviz a Markmap v náhledu, WebAssembly a CSP

- Stav: přijato (issue #401; implementováno v tomtéž PR)
- Datum: 2026-12-13

## Kontext

Vedle Mermaidu a PlantUML přibývají bloky `dot` / `graphviz` (Graphviz) a `markmap` (myšlenková mapa). Graphviz v prohlížeči běží přes WebAssembly (`@viz-js/viz`). CSP náhledu byla `script-src 'self'` bez `unsafe-eval` ([ADR 0002](0002-nahled.md), [04](../04-nahled.md)). Issue 401 požaduje nejdřív ověřit testem v `PreviewKit`, zda se WebAssembly pod CSP spustí, a Graphviz implementovat jen tehdy, když nebude potřeba `unsafe-eval` ani jiné oslabení CSP.

## Ověření WebAssembly (krok 1)

Testy: `Packages/PreviewKit/Tests/PreviewKitTests/GraphDiagramTests.swift` (skutečný `WKWebView`, skutečný balíček stránky, skutečná CSP z `PreviewSchemeHandler`).

1. **Bez změny CSP (`script-src 'self'`) WebAssembly ve `WKWebView` na macOS neběží.** Engine `@viz-js/viz` skončil chybou, kterou stránka předala do `consoleMessages`: `CompileError: Refused to create a WebAssembly object because 'unsafe-eval' or 'wasm-unsafe-eval' is not an allowed source of script in the following Content Security Policy directive: "script-src 'self'"`. Diagram se nevykreslil. (Zjištěno prvním během testu před úpravou CSP.)
2. **S `script-src 'self' 'wasm-unsafe-eval'` se modul zkompiluje, engine běží a diagram se vykreslí**, bez zprávy v konzoli. Test počítá volání `WebAssembly.instantiate`, `compile` a `new WebAssembly.Module` (nenajde-li žádné, selže), takže úspěch nemůže pocházet z náhradní cesty v JavaScriptu.
3. **`'wasm-unsafe-eval'` neotevírá `eval`.** Test ověřuje, že `new Function('return 1')()` dál končí `EvalError`, a že minimální modul (`\0asm`, verze 1) se zkompiluje. `'unsafe-eval'` v CSP není (test `contentSecurityPolicyAllowsNoRemoteCode`).
4. Velikost: chunk Graphviz 1 545 237 B (490 kB gzip), načte se líně při prvním diagramu `dot`. Chunk Markmap 51 kB (17,5 kB gzip), d3 sdílí s Mermaidem. Hlavní `preview.js` se nezvětšil (361 kB, dříve 460 kB; esbuild přeskládal sdílený kód do společných chunků).
5. Doba prvního vykreslení: 0,05 až 0,32 s od `renderNow` po hotové SVG včetně načtení chunku a kompilace WebAssembly (malý graf, macOS, ladicí sestavení testů, tři běhy 0,05 / 0,13 / 0,32 s, závisí na zatížení stroje; ne benchmark). Test hodnotu vypisuje.
6. **Neověřeno: iOS.** Testy jsou psané pro macOS i iOS Simulator (`PageHarness`), ale v tomto PR běžely jen na macOS. Stejný WebKit a stejná direktiva `'wasm-unsafe-eval'` dávají důvod čekat totéž, jistota to není. Do ověření na iOS Simulatoru (CI) je to otevřený bod.

## Rozhodnutí

### CSP: přidat `'wasm-unsafe-eval'`, nic jiného

`script-src 'self' 'wasm-unsafe-eval'`. Dopad na bezpečnost náhledu:

- Dovoluje **jen kompilaci WebAssembly** ze skriptů z `note62://app/`. Neotevírá `eval`, `new Function`, `setTimeout("text")` ani inline skripty; ty zůstávají zakázané (test výše a samotest náhledu).
- Skript, který by modul vytvořil, musí být z `'self'`, tedy z balíčku aplikace. Poznámka z vaultu ani HTML z poznámky (DOMPurify odstraňuje skripty) kód spustit nemohou; nově tu není žádná cesta, jak by obsah poznámky skončil jako spustitelný kód.
- Praktický rozdíl je, že případná chyba v přibalené knihovně nebo v DOMPurify by mohla vykonat WebAssembly, což je ale jen to, co už dnes dělá JavaScript. Útok tím nezískává přístup k síti (`connect-src note62:`), k jiným původům ani k souborům mimo schéma `note62:`.
- Odpovědi vaultu (`note62://vault/…`) mají vlastní CSP `default-src 'none'; sandbox` a změna se jich netýká.
- Podle zadání issue je `'wasm-unsafe-eval'` povolené oslabení a `unsafe-eval` ani jiné oslabení nad jeho rámec nebylo potřeba, proto se Graphviz implementuje.

### Knihovny (verze připnuté přesně v `Web/package.json`)

| Balíček | Verze | Licence (z balíčku) | Poznámka |
| --- | --- | --- | --- |
| `@viz-js/viz` | 3.32.0 | MIT (pole `license` v `package.json`; balíček nemá soubor LICENSE) | Graphviz 16.1.3 a Expat 2.11.0 přeložené do WebAssembly; hlavička modulu uvádí „This distribution contains other software in object code form: Graphviz, Expat“ |
| `markmap-view` | 0.18.13 | MIT (LICENSE, `package.json`) | kreslení mapy, závisí na d3 |
| `markmap-common` | 0.18.9 | MIT (LICENSE, `package.json`) | peer závislost `markmap-view` |
| d3 7.9.2 a jeho moduly | – | ISC (většinou), `d3-ease` a `rw` BSD-3-Clause, `robust-predicates` Unlicense | všechny mají soubor LICENSE |

Licenci **Graphvizu** balíček `@viz-js/viz` neuvádí (jen jmenuje). Ověřeno ze zdrojového archivu, ze kterého je engine postavený (`graphviz-16.1.3.tar.gz` podle `lib/provenance.json`, SHA-256 `af5a548158ed0873eb9ab894a044de0d48ac98ba4d74ea951c7293e07914f298` souhlasí): soubor `COPYING` je **Eclipse Public License v2.0**. Důsledek pro distribuci: EPL-2.0 dovoluje šířit zkompilovaný kód pod vlastními podmínkami aplikace, ale vyžaduje zachovat licenční text a upozornit, kde je zdroj Graphvizu k dispozici (gitlab.com/graphviz/graphviz). Aplikace Graphviz nijak neupravuje. **K potvrzení vlastníkem:** zda to stačí dopsat do přehledu licencí třetích stran a do „O aplikaci“ (ten dnes v repu neexistuje, licence JS závislostí jsou v [11](../11-distribuce.md)).

Poznámka: PlantUML už Graphviz (Viz.js) přibaluje, takže EPL kód v aplikaci je i dnes; ověřena byla jen verze 16.1.3 výše, ne licence Viz.js uvnitř `@plantuml/core`.

### Markmap bez `markmap-lib`

Issue jmenuje `markmap-lib` jako kandidáta. `markmap-lib` by přinesl druhý markdown-it (14, aplikace má 15), druhý KaTeX (0.16), highlight.js, Prism, yaml a další. Osnovu proto převádí malý vlastní převod `Web/src/markmap-outline.js` nad stávajícím markdown-it (nadpisy, vnořené odrážky, odstavce, inline formátování; surové HTML zůstane textem). Přichází se o frontmatter s nastavením mapy, KaTeX a zvýrazňování kódu v uzlech.

`markmap-view` kreslí do SVG, které musí být ve stránce a změřené, a čeká na `requestAnimationFrame` a přechody d3, které se v neviditelné stránce (režim Editor) nespustí a zablokovaly by frontu diagramů. Loader proto přechody nahradí přímými změnami, `requestAnimationFrame` na dobu zavolání nahradí časovačem a celé vykreslení má limit 10 s. Výsledek je statické SVG (všechny uzly rozbalené, `viewBox` místo transformace přiblížení, bez panelu nástrojů a bez posluchačů).

### Sanitizace

Graphviz: DOMPurify s profilem SVG (jako PlantUML). Markmap: DOMPurify s profily SVG a HTML, `foreignObject` povolený a označený jako HTML integrační bod (`HTML_INTEGRATION_POINTS`), zakázané `script`, `iframe`, `object`, `embed`, `form`, `input`, `button`, `img`, `video`, `audio`. Test ověřuje, že skript, obrázek a obslužná funkce události z výstupu zmizí a text uzlu zůstane.

### Barvy

Graphviz: výchozí barva čar, šipek a textu a průhledné pozadí se předají jako výchozí atributy grafu (`-G/-N/-E`) z CSS proměnné `--n62-text`; barvy zapsané ve zdroji mají přednost. Markmap: barvy textu, kódu a odkazů z CSS proměnných tématu (`preview.css`); barvy větví jsou paleta knihovny.

## Co není ověřeno

- iOS (viz výše).
- Vzhled obou diagramů v aplikaci očima (testy kontrolují strukturu SVG, text uzlů, barvu a chyby, ne obraz).
- Export HTML a PDF: diagramy se do exportu dostávají stejnou cestou jako Mermaid a PlantUML (stránka exportu je tatáž a čeká na `diagramsIdle`), ale export Graphvizu a Markmapu nemá vlastní test. Export používá stejnou CSP, takže stránka exportu `'wasm-unsafe-eval'` také potřebuje a dostává ji.
- Velké grafy (paměť a čas WebAssembly na iPhonu).

## Navazuje

- Příkazy lomítkové nabídky „Diagram Graphviz“ a „Myšlenková mapa“ ve skupině Bloky za PlantUML (cs, en) a zmínka v `docs/03-editor.md`: odloženo, `SlashMenu.swift` mění jiný nesloučený PR.
- Otevírání souborů `.dot` / `.gv` (navazuje na #397).
